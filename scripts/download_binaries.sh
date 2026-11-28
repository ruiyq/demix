#!/usr/bin/env bash
#
# Populates Vendor/SherpaOnnx/artifacts with the prebuilt xcframeworks.
# The demo checks them in locally (gitignored) so Xcode and SwiftPM do not
# download ~350 MB on every clean build.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/Vendor/SherpaOnnx/artifacts"
mkdir -p "$DEST"

fetch() {
  local name="$1" url="$2" inner="$3"
  if [[ -d "$DEST/$name" ]]; then
    echo "✓ $name"
    return
  fi
  echo "↓ $name"
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN
  curl -fL --retry 3 --progress-bar -o "$tmp/a.zip" "$url"
  unzip -q "$tmp/a.zip" -d "$tmp/x"
  local found
  found="$(find "$tmp/x" -maxdepth 3 -type d -name "$inner" | head -n 1)"
  [[ -n "$found" ]] || { echo "✗ $inner not found in $name" >&2; exit 1; }
  cp -R "$found" "$DEST/$name"
}

fetch "sherpa-onnx-ios.xcframework" \
  "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.2-ios-static.xcframework.zip" \
  "sherpa-onnx.xcframework"

fetch "sherpa-onnx-macos.xcframework" \
  "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.2-macos-static.xcframework.zip" \
  "sherpa-onnx.xcframework"

fetch "onnxruntime-ios.xcframework" \
  "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-ios-static-xcframework-1.28.2.xcframework.zip" \
  "onnxruntime.xcframework"

fetch "onnxruntime-macos.xcframework" \
  "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-macos-static-xcframework-1.28.2.xcframework.zip" \
  "onnxruntime.xcframework"

du -sh "$DEST"/*
