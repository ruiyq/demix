// Direct ONNX Runtime + vDSP prototype for UVR MDX-Net 3.
//
// Bypasses sherpa-onnx's per-chunk padding/splitting: one 5.92 s window
// becomes exactly one 256-frame model call. Build/run instructions are in
// README "MDX 直连原型" (or the command at the bottom of this file).
#include <Accelerate/Accelerate.h>
#include <onnxruntime_c_api.h>
#include "coreml_provider_factory.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

namespace {

constexpr int kSampleRate = 44100;
constexpr int kFFT = 4096;
constexpr int kHop = 1024;
constexpr int kFrames = 256;
constexpr int kSegment = 261120;  // 255 * hop; center pad -> 256 frames
constexpr int kBins = kFFT / 2 + 1;  // 2049
constexpr int kDimF = 2048;          // model input bins
constexpr int kChannels = 2;

struct Audio {
  int sampleRate = kSampleRate;
  std::vector<float> left;
  std::vector<float> right;
};

uint32_t ReadU32(const unsigned char *p) {
  return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) |
         (uint32_t(p[3]) << 24);
}

uint16_t ReadU16(const unsigned char *p) {
  return uint16_t(p[0]) | (uint16_t(p[1]) << 8);
}

bool ReadWav(const std::string &path, Audio *audio) {
  std::ifstream in(path, std::ios::binary);
  if (!in) return false;
  std::vector<unsigned char> bytes((std::istreambuf_iterator<char>(in)),
                                   std::istreambuf_iterator<char>());
  if (bytes.size() < 12 || std::memcmp(bytes.data(), "RIFF", 4) != 0 ||
      std::memcmp(bytes.data() + 8, "WAVE", 4) != 0) {
    return false;
  }

  uint16_t format = 0, channels = 0, bits = 0;
  uint32_t sampleRate = 0;
  const unsigned char *data = nullptr;
  size_t dataSize = 0;

  size_t pos = 12;
  while (pos + 8 <= bytes.size()) {
    const unsigned char *chunk = bytes.data() + pos;
    uint32_t size = ReadU32(chunk + 4);
    const unsigned char *body = chunk + 8;
    if (std::memcmp(chunk, "fmt ", 4) == 0 && size >= 16) {
      format = ReadU16(body);
      channels = ReadU16(body + 2);
      sampleRate = ReadU32(body + 4);
      bits = ReadU16(body + 14);
    } else if (std::memcmp(chunk, "data", 4) == 0) {
      data = body;
      dataSize = size;
    }
    pos += 8 + size + (size & 1);
  }

  if (!data || channels != 2 || sampleRate != kSampleRate) return false;
  audio->sampleRate = int(sampleRate);
  audio->left.clear();
  audio->right.clear();

  if (format == 1 && bits == 16) {
    size_t frames = dataSize / 4;
    audio->left.resize(frames);
    audio->right.resize(frames);
    for (size_t i = 0; i < frames; ++i) {
      int16_t l = int16_t(ReadU16(data + i * 4));
      int16_t r = int16_t(ReadU16(data + i * 4 + 2));
      audio->left[i] = float(l) / 32768.0f;
      audio->right[i] = float(r) / 32768.0f;
    }
    return true;
  }
  if (format == 3 && bits == 32) {
    size_t frames = dataSize / 8;
    audio->left.resize(frames);
    audio->right.resize(frames);
    std::memcpy(audio->left.data(), data, frames * 4);
    for (size_t i = 0; i < frames; ++i) {
      float r;
      std::memcpy(&r, data + frames * 4 + i * 4, 4);
      audio->right[i] = r;
    }
    return true;
  }
  return false;
}

void WriteU32(std::ofstream &out, uint32_t v) {
  unsigned char b[4] = {uint8_t(v), uint8_t(v >> 8), uint8_t(v >> 16),
                        uint8_t(v >> 24)};
  out.write(reinterpret_cast<char *>(b), 4);
}

void WriteU16(std::ofstream &out, uint16_t v) {
  unsigned char b[2] = {uint8_t(v), uint8_t(v >> 8)};
  out.write(reinterpret_cast<char *>(b), 2);
}

bool WriteWav(const std::string &path, const std::vector<float> &left,
              const std::vector<float> &right, int sampleRate = kSampleRate) {
  std::ofstream out(path, std::ios::binary);
  if (!out) return false;
  size_t frames = std::min(left.size(), right.size());
  uint32_t dataBytes = uint32_t(frames * 2 * 4);
  out.write("RIFF", 4);
  WriteU32(out, 36 + dataBytes);
  out.write("WAVE", 4);
  out.write("fmt ", 4);
  WriteU32(out, 16);
  WriteU16(out, 3);  // IEEE float
  WriteU16(out, 2);
  WriteU32(out, uint32_t(sampleRate));
  WriteU32(out, uint32_t(sampleRate * 2 * 4));
  WriteU16(out, 8);
  WriteU16(out, 32);
  out.write("data", 4);
  WriteU32(out, dataBytes);
  for (size_t i = 0; i < frames; ++i) {
    out.write(reinterpret_cast<const char *>(&left[i]), 4);
    out.write(reinterpret_cast<const char *>(&right[i]), 4);
  }
  return bool(out);
}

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

struct ComplexSpec {
  std::vector<float> real;  // [frames][bins]
  std::vector<float> imag;
};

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
    imagp[0] = 0;  // Nyquist bin is dropped by the model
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

struct MdxOrtSession {
  const OrtApi *api = nullptr;
  OrtEnv *env = nullptr;
  OrtSession *session = nullptr;
  OrtMemoryInfo *memory = nullptr;
  std::string inputName;
  std::string outputName;
  std::vector<int64_t> inputDims;
  std::vector<int64_t> outputDims;

  ~MdxOrtSession() {
    if (session) api->ReleaseSession(session);
    if (memory) api->ReleaseMemoryInfo(memory);
    if (env) api->ReleaseEnv(env);
  }
};

bool Check(OrtStatus *status, const char *what) {
  if (!status) return true;
  const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
  std::fprintf(stderr, "%s: %s\n", what, api->GetErrorMessage(status));
  api->ReleaseStatus(status);
  return false;
}

bool CreateSession(const std::string &modelPath, MdxOrtSession *out) {
  const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
  out->api = api;
  if (!Check(api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "mdx-proto", &out->env),
             "CreateEnv")) return false;
  OrtSessionOptions *options = nullptr;
  if (!Check(api->CreateSessionOptions(&options), "CreateSessionOptions"))
    return false;
  api->SetIntraOpNumThreads(options, 4);
  api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL);
  if (std::getenv("MDX_COREML") != nullptr) {
    uint32_t flags = COREML_FLAG_CREATE_MLPROGRAM |
                     COREML_FLAG_USE_CPU_AND_GPU |
                     COREML_FLAG_ENABLE_ON_SUBGRAPH;
    if (!Check(OrtSessionOptionsAppendExecutionProvider_CoreML(options, flags),
               "AppendCoreML")) {
      api->ReleaseSessionOptions(options);
      return false;
    }
    std::printf("CoreML EP requested\n");
  }
  if (!Check(api->CreateSession(out->env, modelPath.c_str(), options,
                                &out->session), "CreateSession")) {
    api->ReleaseSessionOptions(options);
    return false;
  }
  api->ReleaseSessionOptions(options);

  OrtAllocator *allocator = nullptr;
  api->GetAllocatorWithDefaultOptions(&allocator);
  size_t count = 0;
  api->SessionGetInputCount(out->session, &count);
  char *name = nullptr;
  api->SessionGetInputName(out->session, 0, allocator, &name);
  out->inputName = name;
  api->AllocatorFree(allocator, name);

  api->SessionGetOutputCount(out->session, &count);
  api->SessionGetOutputName(out->session, 0, allocator, &name);
  out->outputName = name;
  api->AllocatorFree(allocator, name);

  OrtTypeInfo *typeInfo = nullptr;
  api->SessionGetInputTypeInfo(out->session, 0, &typeInfo);
  const OrtTensorTypeAndShapeInfo *tensorInfo = nullptr;
  api->CastTypeInfoToTensorInfo(typeInfo, &tensorInfo);
  size_t dimCount = 0;
  api->GetDimensionsCount(tensorInfo, &dimCount);
  out->inputDims.resize(dimCount);
  api->GetDimensions(tensorInfo, out->inputDims.data(), dimCount);
  api->ReleaseTypeInfo(typeInfo);

  typeInfo = nullptr;
  api->SessionGetOutputTypeInfo(out->session, 0, &typeInfo);
  api->CastTypeInfoToTensorInfo(typeInfo, &tensorInfo);
  api->GetDimensionsCount(tensorInfo, &dimCount);
  out->outputDims.resize(dimCount);
  api->GetDimensions(tensorInfo, out->outputDims.data(), dimCount);
  api->ReleaseTypeInfo(typeInfo);

  api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &out->memory);
  std::printf("input name=%s dims=", out->inputName.c_str());
  for (auto d : out->inputDims) std::printf("%lld ", (long long)d);
  std::printf(" output name=%s dims=", out->outputName.c_str());
  for (auto d : out->outputDims) std::printf("%lld ", (long long)d);
  std::printf("\n");
  return true;
}

bool RunModel(MdxOrtSession *s, std::vector<float> *input,
              std::vector<float> *output, double *milliseconds) {
  const OrtApi *api = s->api;
  std::array<int64_t, 4> dims{1, 4, kDimF, kFrames};
  OrtValue *inputTensor = nullptr;
  if (!Check(api->CreateTensorWithDataAsOrtValue(
                 s->memory, input->data(), input->size() * 4, dims.data(),
                 dims.size(), ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                 &inputTensor),
             "CreateInputTensor")) return false;

  const char *inputNames[] = {s->inputName.c_str()};
  const char *outputNames[] = {s->outputName.c_str()};
  OrtValue *outputTensor = nullptr;

  auto t0 = std::chrono::steady_clock::now();
  bool ok = Check(api->Run(s->session, nullptr, inputNames, &inputTensor, 1,
                           outputNames, 1, &outputTensor),
                  "OrtRun");
  auto t1 = std::chrono::steady_clock::now();
  *milliseconds = std::chrono::duration<double, std::milli>(t1 - t0).count();
  api->ReleaseValue(inputTensor);
  if (!ok) return false;

  float *data = nullptr;
  api->GetTensorMutableData(outputTensor, reinterpret_cast<void **>(&data));
  OrtTensorTypeAndShapeInfo *info = nullptr;
  api->GetTensorTypeAndShape(outputTensor, &info);
  size_t count = 0;
  api->GetTensorShapeElementCount(info, &count);
  api->ReleaseTensorTypeAndShapeInfo(info);
  output->assign(data, data + count);
  api->ReleaseValue(outputTensor);
  return true;
}

void FillModelInput(const ComplexSpec &left, const ComplexSpec &right,
                    std::vector<float> *input) {
  input->assign(size_t(4) * kDimF * kFrames, 0.0f);
  float *p = input->data();
  // [channel][bin][frame], matching sherpa's UVR layout.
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


struct Stems {
  std::vector<float> vocalsL, vocalsR, accompL, accompR;
  double modelMs = 0;
  double totalMs = 0;
};

Stems ProcessWindow(MdxOrtSession *session, const std::vector<float> &left,
                    const std::vector<float> &right,
                    const std::vector<float> &window, FFTSetup setup) {
  auto t0 = std::chrono::steady_clock::now();
  auto leftSpec = ForwardSTFT(left, window, setup);
  auto rightSpec = ForwardSTFT(right, window, setup);
  std::vector<float> input;
  FillModelInput(leftSpec, rightSpec, &input);
  std::vector<float> output;
  double modelMs = 0;
  if (!RunModel(session, &input, &output, &modelMs)) std::exit(2);

  ComplexSpec outL, outR;
  ExtractVocals(output, &outL, &outR);
  Stems s;
  s.vocalsL = InverseSTFT(outL, window, setup);
  s.vocalsR = InverseSTFT(outR, window, setup);
  s.accompL.resize(kSegment);
  s.accompR.resize(kSegment);
  for (int i = 0; i < kSegment; ++i) {
    s.accompL[i] = left[i] - s.vocalsL[i];
    s.accompR[i] = right[i] - s.vocalsR[i];
  }
  s.modelMs = modelMs;
  s.totalMs = std::chrono::duration<double, std::milli>(
                  std::chrono::steady_clock::now() - t0)
                  .count();
  return s;
}

}  // namespace

int main(int argc, char **argv) {
  if (argc < 3) {
    std::fprintf(stderr,
                 "usage: %s <model.onnx> <input.wav> [out-prefix]\n", argv[0]);
    return 1;
  }
  Audio audio;
  if (!ReadWav(argv[2], &audio)) {
    std::fprintf(stderr, "cannot read %s (expect 44.1k stereo PCM16/float32)\n",
                 argv[2]);
    return 1;
  }
  std::string prefix = argc >= 4 ? argv[3] : "/tmp/mdx_direct";
  size_t total = std::min(audio.left.size(), audio.right.size());

  const int overlap = 65280;
  const int step = kSegment - overlap;
  const int dropFrames = 0;

  auto window = HannWindow();
  FFTSetup setup = vDSP_create_fftsetup(12, FFT_RADIX2);
  MdxOrtSession session;
  if (!CreateSession(argv[1], &session)) return 1;

  std::vector<float> outVL(total), outVR(total), outAL(total), outAR(total);
  std::vector<float> prevVL, prevVR, prevAL, prevAR;
  double totalMs = 0;
  int windows = 0;

  for (size_t start = 0; start < total; start += step) {
    size_t valid = std::min<size_t>(kSegment, total - start);
    std::vector<float> wl(kSegment, 0.0f), wr(kSegment, 0.0f);
    std::memcpy(wl.data(), audio.left.data() + start, valid * 4);
    std::memcpy(wr.data(), audio.right.data() + start, valid * 4);

    Stems stems = ProcessWindow(&session, wl, wr, window, setup);
    totalMs += stems.totalMs;
    ++windows;
    std::printf("window %d @ %.2fs infer=%.1fms total=%.1fms\n", windows,
                double(start) / kSampleRate, stems.modelMs, stems.totalMs);

    size_t emit = std::min<size_t>(step, total - start);
    if (windows == 1) {
      for (size_t i = 0; i < emit; ++i) {
        outVL[start + i] = stems.vocalsL[i];
        outVR[start + i] = stems.vocalsR[i];
        outAL[start + i] = stems.accompL[i];
        outAR[start + i] = stems.accompR[i];
      }
    } else {
      size_t fade = std::min<size_t>(overlap, emit);
      for (size_t i = 0; i < fade; ++i) {
        float t = fade > 1 ? float(i) / float(fade - 1) : 1.0f;
        outVL[start + i] = prevVL[i] * (1 - t) + stems.vocalsL[i] * t;
        outVR[start + i] = prevVR[i] * (1 - t) + stems.vocalsR[i] * t;
        outAL[start + i] = prevAL[i] * (1 - t) + stems.accompL[i] * t;
        outAR[start + i] = prevAR[i] * (1 - t) + stems.accompR[i] * t;
      }
      for (size_t i = fade; i < emit; ++i) {
        outVL[start + i] = stems.vocalsL[i];
        outVR[start + i] = stems.vocalsR[i];
        outAL[start + i] = stems.accompL[i];
        outAR[start + i] = stems.accompR[i];
      }
    }

    prevVL.assign(stems.vocalsL.begin() + step, stems.vocalsL.begin() + kSegment);
    prevVR.assign(stems.vocalsR.begin() + step, stems.vocalsR.begin() + kSegment);
    prevAL.assign(stems.accompL.begin() + step, stems.accompL.begin() + kSegment);
    prevAR.assign(stems.accompR.begin() + step, stems.accompR.begin() + kSegment);
    if (start + step >= total) break;
  }

  double audioSeconds = double(total - dropFrames) / kSampleRate;
  std::printf("total: %d windows, %.1f ms, audio %.2fs, RTF %.3f (%.1fx)\n",
              windows, totalMs, audioSeconds, totalMs / 1000.0 / audioSeconds,
              audioSeconds / std::max(1e-9, totalMs / 1000.0));

  WriteWav(prefix + "-vocals.wav", outVL, outVR);
  WriteWav(prefix + "-accomp.wav", outAL, outAR);
  vDSP_destroy_fftsetup(setup);
  return 0;
}
