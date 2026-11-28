#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORT="$ROOT/Vendor/SherpaOnnx/artifacts/onnxruntime-macos.xcframework/macos-arm64_x86_64"

clang++ -std=c++17 -O3 -DNDEBUG \
  -I "$ORT/onnxruntime.framework/Headers" \
  "$ROOT/Tools/mdx_proto/mdx_proto.cpp" \
  -F "$ORT" \
  -framework onnxruntime \
  -framework Accelerate \
  -framework CoreML \
  -framework Foundation \
  -lc++ \
  -Wl,-undefined,dynamic_lookup \
  -o "$ROOT/Tools/mdx_proto/mdx_proto"

echo "built $ROOT/Tools/mdx_proto/mdx_proto"
