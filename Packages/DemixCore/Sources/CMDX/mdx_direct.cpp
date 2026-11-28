// Direct ONNX Runtime + vDSP implementation of UVR MDX-Net 3.
//
// Unlike sherpa-onnx's offline wrapper, this processes each 5.92 s window with
// exactly one [1,4,2048,256] model call (no gen_size splitting/padding).
#include "mdx_direct.h"

#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "coreml_provider_factory.h"
#include "onnxruntime_c_api.h"

struct MdxDirectSession {
  const OrtApi *api = nullptr;
  OrtEnv *env = nullptr;
  OrtSession *session = nullptr;
  OrtMemoryInfo *memory = nullptr;
  std::string inputName;
  std::string outputName;
  std::string provider;
  std::vector<float> window;
  FFTSetup fft = nullptr;
  std::mutex mutex;

  ~MdxDirectSession() {
    if (session) api->ReleaseSession(session);
    if (memory) api->ReleaseMemoryInfo(memory);
    if (env) api->ReleaseEnv(env);
    if (fft) vDSP_destroy_fftsetup(fft);
  }
};

namespace {

constexpr int kSampleRate = 44100;
constexpr int kFFT = 4096;
constexpr int kHop = 1024;
constexpr int kFrames = 256;
constexpr int kSegment = 261120;
constexpr int kBins = kFFT / 2 + 1;
constexpr int kDimF = 2048;

struct ComplexSpec {
  std::vector<float> real;  // [frames][bins]
  std::vector<float> imag;
};

std::vector<float> HannWindow() {
  std::vector<float> w(kFFT);
  for (int i = 0; i < kFFT; ++i) {
    w[i] = 0.5f * (1.0f - std::cos(2.0f * float(M_PI) * i / kFFT));
  }
  return w;
}

std::vector<float> ReflectPad(const std::vector<float> &x, int pad) {
  std::vector<float> out(x.size() + 2 * pad);
  for (int i = 0; i < pad; ++i) {
    out[pad - 1 - i] = x[i + 1];
    out[pad + int(x.size()) + i] = x[x.size() - 2 - i];
  }
  for (size_t i = 0; i < x.size(); ++i) out[pad + i] = x[i];
  return out;
}

ComplexSpec ForwardSTFT(const std::vector<float> &signal,
                        const std::vector<float> &window, FFTSetup setup) {
  const int log2n = 12;
  const int half = kFFT / 2;
  auto padded = ReflectPad(signal, kFFT / 2);
  ComplexSpec spec;
  spec.real.assign(size_t(kFrames) * kBins, 0);
  spec.imag.assign(size_t(kFrames) * kBins, 0);

  std::vector<float> frame(kFFT);
  std::vector<float> realp(half), imagp(half);
  for (int f = 0; f < kFrames; ++f) {
    std::memcpy(frame.data(), padded.data() + f * kHop, kFFT * 4);
    vDSP_vmul(frame.data(), 1, window.data(), 1, frame.data(), 1, kFFT);
    auto *complex = reinterpret_cast<DSPComplex *>(frame.data());
    DSPSplitComplex split{realp.data(), imagp.data()};
    vDSP_ctoz(complex, 2, &split, 1, half);
    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward));

    spec.real[size_t(f) * kBins + 0] = realp[0] * 0.5f;
    spec.imag[size_t(f) * kBins + 0] = 0;
    spec.real[size_t(f) * kBins + half] = imagp[0] * 0.5f;
    spec.imag[size_t(f) * kBins + half] = 0;
    for (int k = 1; k < half; ++k) {
      spec.real[size_t(f) * kBins + k] = realp[k] * 0.5f;
      spec.imag[size_t(f) * kBins + k] = imagp[k] * 0.5f;
    }
  }
  return spec;
}

std::vector<float> InverseSTFT(const ComplexSpec &spec,
                               const std::vector<float> &window,
                               FFTSetup setup) {
  const int log2n = 12;
  const int half = kFFT / 2;
  const int total = kFFT + (kFrames - 1) * kHop;
  std::vector<float> out(total, 0.0f);
  std::vector<float> denom(total, 0.0f);
  std::vector<float> frame(kFFT);
  std::vector<float> realp(half), imagp(half);

  for (int f = 0; f < kFrames; ++f) {
    const float *r = spec.real.data() + size_t(f) * kBins;
    const float *im = spec.imag.data() + size_t(f) * kBins;
    realp[0] = r[0] * 2.0f;
    imagp[0] = 0;
    for (int k = 1; k < half; ++k) {
      realp[k] = r[k] * 2.0f;
      imagp[k] = im[k] * 2.0f;
    }
    DSPSplitComplex split{realp.data(), imagp.data()};
    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse));
    auto *complex = reinterpret_cast<DSPComplex *>(frame.data());
    vDSP_ztoc(&split, 1, complex, 2, half);

    float scale = 1.0f / float(2 * kFFT);
    vDSP_vsmul(frame.data(), 1, &scale, frame.data(), 1, kFFT);
    vDSP_vmul(frame.data(), 1, window.data(), 1, frame.data(), 1, kFFT);

    int start = f * kHop;
    for (int i = 0; i < kFFT; ++i) {
      out[start + i] += frame[i];
      denom[start + i] += window[i] * window[i];
    }
  }
  for (int i = 0; i < total; ++i) {
    if (denom[i] > 1e-8f) out[i] /= denom[i];
  }
  return std::vector<float>(out.begin() + kFFT / 2,
                            out.end() - kFFT / 2);
}

void FillModelInput(const ComplexSpec &left, const ComplexSpec &right,
                    std::vector<float> *input) {
  input->assign(size_t(4) * kDimF * kFrames, 0.0f);
  float *p = input->data();
  // [channel][bin][frame] with channels L real, L imag, R real, R imag.
  for (int j = 0; j < kDimF; ++j) {
    for (int f = 0; f < kFrames; ++f) {
      *p++ = left.real[size_t(f) * kBins + j];
    }
  }
  for (int j = 0; j < kDimF; ++j) {
    for (int f = 0; f < kFrames; ++f) {
      *p++ = left.imag[size_t(f) * kBins + j];
    }
  }
  for (int j = 0; j < kDimF; ++j) {
    for (int f = 0; f < kFrames; ++f) {
      *p++ = right.real[size_t(f) * kBins + j];
    }
  }
  for (int j = 0; j < kDimF; ++j) {
    for (int f = 0; f < kFrames; ++f) {
      *p++ = right.imag[size_t(f) * kBins + j];
    }
  }
}

void ExtractVocals(const std::vector<float> &output, ComplexSpec *left,
                   ComplexSpec *right) {
  const size_t plane = size_t(kDimF) * kFrames;
  left->real.assign(size_t(kFrames) * kBins, 0);
  left->imag.assign(size_t(kFrames) * kBins, 0);
  right->real.assign(size_t(kFrames) * kBins, 0);
  right->imag.assign(size_t(kFrames) * kBins, 0);
  for (int j = 0; j < kDimF; ++j) {
    for (int f = 0; f < kFrames; ++f) {
      left->real[size_t(f) * kBins + j] = output[0 * plane + size_t(j) * kFrames + f];
      left->imag[size_t(f) * kBins + j] = output[1 * plane + size_t(j) * kFrames + f];
      right->real[size_t(f) * kBins + j] = output[2 * plane + size_t(j) * kFrames + f];
      right->imag[size_t(f) * kBins + j] = output[3 * plane + size_t(j) * kFrames + f];
    }
  }
}

void SetError(char *error, size_t errorLen, const std::string &message) {
  if (error != nullptr && errorLen > 0) {
    std::snprintf(error, errorLen, "%s", message.c_str());
  }
}

bool CheckOrt(const OrtApi *api, OrtStatus *status, char *error,
              size_t errorLen, const char *what) {
  if (status == nullptr) return true;
  std::string message = std::string(what) + ": " + api->GetErrorMessage(status);
  SetError(error, errorLen, message);
  api->ReleaseStatus(status);
  return false;
}

bool RunModel(MdxDirectSession *s, const std::vector<float> &input,
              std::vector<float> *output, char *error, size_t errorLen) {
  const OrtApi *api = s->api;
  std::array<int64_t, 4> dims{1, 4, kDimF, kFrames};
  OrtValue *inputTensor = nullptr;
  if (!CheckOrt(api,
                api->CreateTensorWithDataAsOrtValue(
                    s->memory, const_cast<float *>(input.data()),
                    input.size() * sizeof(float), dims.data(), dims.size(),
                    ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputTensor),
                error, errorLen, "CreateInputTensor")) {
    return false;
  }

  const char *inputNames[] = {s->inputName.c_str()};
  const char *outputNames[] = {s->outputName.c_str()};
  OrtValue *outputTensor = nullptr;
  bool ok = CheckOrt(
      api,
      api->Run(s->session, nullptr, inputNames, &inputTensor, 1, outputNames, 1,
               &outputTensor),
      error, errorLen, "OrtRun");
  api->ReleaseValue(inputTensor);
  if (!ok) return false;

  float *data = nullptr;
  if (!CheckOrt(api, api->GetTensorMutableData(outputTensor,
                                               reinterpret_cast<void **>(&data)),
                error, errorLen, "GetTensorData")) {
    api->ReleaseValue(outputTensor);
    return false;
  }
  OrtTensorTypeAndShapeInfo *info = nullptr;
  api->GetTensorTypeAndShape(outputTensor, &info);
  size_t count = 0;
  api->GetTensorShapeElementCount(info, &count);
  api->ReleaseTensorTypeAndShapeInfo(info);
  output->assign(data, data + count);
  api->ReleaseValue(outputTensor);
  return true;
}

}  // namespace



extern "C" int mdx_direct_segment_frames(void) { return kSegment; }

extern "C" MdxDirectSession *mdx_direct_create(const char *model_path,
                                               int use_coreml,
                                               char *error,
                                               size_t error_len) {
  if (model_path == nullptr || *model_path == '\0') {
    SetError(error, error_len, "model path is empty");
    return nullptr;
  }

  auto *s = new MdxDirectSession();
  s->api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
  const OrtApi *api = s->api;

  if (!CheckOrt(api, api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "demix-mdx",
                                    &s->env),
                error, error_len, "CreateEnv")) {
    delete s;
    return nullptr;
  }

  auto create = [&](bool coreml, std::string *provider) -> bool {
    OrtSessionOptions *options = nullptr;
    if (!CheckOrt(api, api->CreateSessionOptions(&options), error, error_len,
                  "CreateSessionOptions")) {
      return false;
    }
    api->SetIntraOpNumThreads(options, 4);
    api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL);
    // The UVR ONNX input is [batch_size,4,2048,256] with a symbolic batch.
    // Pinning it to 1 lets CoreML EP take the whole graph instead of falling
    // back on "unbounded dimension" partitions.
    OrtStatus *overrideStatus =
        api->AddFreeDimensionOverrideByName(options, "batch_size", 1);
    if (overrideStatus != nullptr) {
      api->ReleaseStatus(overrideStatus);
    }
    if (coreml) {
      uint32_t flags = COREML_FLAG_CREATE_MLPROGRAM |
                       COREML_FLAG_USE_CPU_AND_GPU |
                       COREML_FLAG_ENABLE_ON_SUBGRAPH;
      OrtStatus *status =
          OrtSessionOptionsAppendExecutionProvider_CoreML(options, flags);
      if (status != nullptr) {
        api->ReleaseStatus(status);
        api->ReleaseSessionOptions(options);
        return false;
      }
    }
    OrtStatus *status =
        api->CreateSession(s->env, model_path, options, &s->session);
    api->ReleaseSessionOptions(options);
    if (status != nullptr) {
      api->ReleaseStatus(status);
      return false;
    }
    *provider = coreml ? "CoreML EP (CPU+GPU)" : "CPU";
    return true;
  };

  bool created = false;
  if (use_coreml) {
    created = create(true, &s->provider);
    if (!created) {
      std::fprintf(stderr, "[MDXDirect] CoreML EP failed, falling back to CPU\n");
    }
  }
  if (!created) {
    created = create(false, &s->provider);
  }
  if (!created) {
    SetError(error, error_len, "failed to create ORT session");
    delete s;
    return nullptr;
  }

  OrtAllocator *allocator = nullptr;
  api->GetAllocatorWithDefaultOptions(&allocator);
  char *name = nullptr;
  api->SessionGetInputName(s->session, 0, allocator, &name);
  s->inputName = name;
  api->AllocatorFree(allocator, name);
  api->SessionGetOutputName(s->session, 0, allocator, &name);
  s->outputName = name;
  api->AllocatorFree(allocator, name);

  OrtTypeInfo *typeInfo = nullptr;
  const OrtTensorTypeAndShapeInfo *tensorInfo = nullptr;
  api->SessionGetInputTypeInfo(s->session, 0, &typeInfo);
  api->CastTypeInfoToTensorInfo(typeInfo, &tensorInfo);
  size_t dimCount = 0;
  api->GetDimensionsCount(tensorInfo, &dimCount);
  std::vector<int64_t> dims(dimCount);
  api->GetDimensions(tensorInfo, dims.data(), dimCount);
  api->ReleaseTypeInfo(typeInfo);
  if (dims.size() != 4 || dims[1] != 4 || dims[2] != kDimF ||
      dims[3] != kFrames) {
    SetError(error, error_len, "unexpected MDX model input shape");
    delete s;
    return nullptr;
  }

  if (!CheckOrt(api,
                api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault,
                                         &s->memory),
                error, error_len, "CreateMemoryInfo")) {
    delete s;
    return nullptr;
  }

  s->window = HannWindow();
  s->fft = vDSP_create_fftsetup(12, FFT_RADIX2);
  if (s->fft == nullptr) {
    SetError(error, error_len, "vDSP fft setup failed");
    delete s;
    return nullptr;
  }

  std::fprintf(stderr, "[MDXDirect] session ready: %s input=%s output=%s\n",
               s->provider.c_str(), s->inputName.c_str(),
               s->outputName.c_str());
  return s;
}

extern "C" void mdx_direct_destroy(MdxDirectSession *session) {
  delete session;
}

extern "C" const char *mdx_direct_provider(const MdxDirectSession *session) {
  return session != nullptr ? session->provider.c_str() : "CPU";
}

extern "C" int mdx_direct_process(MdxDirectSession *s, const float *left,
                                  const float *right, int frames,
                                  float *vocals_left, float *vocals_right,
                                  float *accomp_left, float *accomp_right,
                                  char *error, size_t error_len) {
  if (s == nullptr || left == nullptr || right == nullptr ||
      vocals_left == nullptr || vocals_right == nullptr ||
      accomp_left == nullptr || accomp_right == nullptr) {
    SetError(error, error_len, "null argument");
    return -1;
  }

  std::lock_guard<std::mutex> lock(s->mutex);
  std::vector<float> wl(kSegment, 0.0f), wr(kSegment, 0.0f);
  int copyFrames = std::min(std::max(0, frames), kSegment);
  std::memcpy(wl.data(), left, size_t(copyFrames) * sizeof(float));
  std::memcpy(wr.data(), right, size_t(copyFrames) * sizeof(float));

  auto leftSpec = ForwardSTFT(wl, s->window, s->fft);
  auto rightSpec = ForwardSTFT(wr, s->window, s->fft);
  std::vector<float> input;
  FillModelInput(leftSpec, rightSpec, &input);
  std::vector<float> output;
  if (!RunModel(s, input, &output, error, error_len)) return -2;

  ComplexSpec outL, outR;
  ExtractVocals(output, &outL, &outR);
  auto vl = InverseSTFT(outL, s->window, s->fft);
  auto vr = InverseSTFT(outR, s->window, s->fft);
  if (int(vl.size()) != kSegment || int(vr.size()) != kSegment) {
    SetError(error, error_len, "inverse STFT produced the wrong length");
    return -3;
  }

  std::memcpy(vocals_left, vl.data(), kSegment * sizeof(float));
  std::memcpy(vocals_right, vr.data(), kSegment * sizeof(float));
  for (int i = 0; i < kSegment; ++i) {
    accomp_left[i] = wl[i] - vl[i];
    accomp_right[i] = wr[i] - vr[i];
  }
  return 0;
}
