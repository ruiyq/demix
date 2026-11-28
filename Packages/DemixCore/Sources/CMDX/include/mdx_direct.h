#ifndef DEMIX_MDX_DIRECT_H_
#define DEMIX_MDX_DIRECT_H_

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MdxDirectSession MdxDirectSession;

/// Number of samples in one UVR MDX-Net window (5.92 s at 44.1 kHz).
int mdx_direct_segment_frames(void);

/// Creates an ONNX Runtime session for UVR_MDXNET_3_9662.onnx.
/// If use_coreml is non-zero, tries the CoreML EP (CPU+GPU) and falls back to
/// the CPU provider if session creation fails.
MdxDirectSession *mdx_direct_create(const char *model_path, int use_coreml,
                                    char *error, size_t error_len);

void mdx_direct_destroy(MdxDirectSession *session);

/// Processes exactly one 5.92 s stereo window. `frames` may be shorter; the
/// input is zero-padded internally and all four output buffers must hold
/// mdx_direct_segment_frames() samples.
int mdx_direct_process(MdxDirectSession *session, const float *left,
                       const float *right, int frames, float *vocals_left,
                       float *vocals_right, float *accomp_left,
                       float *accomp_right, char *error, size_t error_len);

/// "CoreML EP (CPU+GPU)" or "CPU".
const char *mdx_direct_provider(const MdxDirectSession *session);

#ifdef __cplusplus
}
#endif

#endif  // DEMIX_MDX_DIRECT_H_
