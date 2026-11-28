#!/usr/bin/env bash
#
# Fetches the source-separation models and demo audio used by the iOS demo
# and by Packages/DemixCore/Sources/SeparationCheck.
#
#   App/Resources/Models/UVR_MDXNET_3_9662.onnx          (~28 MB, UVR MDX-Net 3)
#   App/Resources/Models/spleeter/{vocals,accompaniment}.fp16.onnx (2 x ~17 MB)
#   Samples/qi-feng-le-zh.wav                            (44.1 kHz stereo, 26 s)
#
# Sources: k2-fsa/sherpa-onnx release tag "source-separation-models".
# Idempotent: existing files are verified by SHA-256 and skipped.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODELS="$ROOT/App/Resources/Models"
SAMPLES="$ROOT/Samples"
BASE="${SHERPA_ONNX_MODELS_BASE:-https://github.com/k2-fsa/sherpa-onnx/releases/download/source-separation-models}"

sha256() { shasum -a 256 "$1" | awk '{print $1}'; }

fetch() {
  local name="$1" url="$2" want="$3" dest="$4"
  if [[ -f "$dest" && "$(sha256 "$dest")" == "$want" ]]; then
    printf '  ✓ %s (cached)\n' "$name"
    return
  fi
  printf '  ↓ %s\n' "$name"
  curl -fsSL --retry 3 --continue-at - -o "$dest.part" "$url"
  local got
  got="$(sha256 "$dest.part")"
  if [[ "$got" != "$want" ]]; then
    rm -f "$dest.part"
    printf '校验失败：%s\n  期望 %s\n  实际 %s\n' "$name" "$want" "$got" >&2
    exit 1
  fi
  mv "$dest.part" "$dest"
}

mkdir -p "$MODELS" "$SAMPLES"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "UVR MDX-Net 3"
fetch "UVR_MDXNET_3_9662.onnx" \
  "$BASE/UVR_MDXNET_3_9662.onnx" \
  "2139f8df7302e33ca8d3b36bbe20509e6e2a5cf959f79cde5698177683cd9c70" \
  "$MODELS/UVR_MDXNET_3_9662.onnx"

echo "Spleeter 2stems fp16"
if [[ -f "$MODELS/spleeter/vocals.fp16.onnx" && -f "$MODELS/spleeter/accompaniment.fp16.onnx" ]]; then
  printf '  ✓ spleeter/ (cached)\n'
else
  fetch "sherpa-onnx-spleeter-2stems-fp16.tar.bz2" \
    "$BASE/sherpa-onnx-spleeter-2stems-fp16.tar.bz2" \
    "d54561979bd2e08a51e7dbd99ac36bb47564e089eefd403636dbca93e811bba2" \
    "$tmp/spleeter.tar.bz2"
  rm -rf "$MODELS/spleeter"
  mkdir -p "$MODELS/spleeter"
  tar -xjf "$tmp/spleeter.tar.bz2" -C "$MODELS/spleeter" --strip-components=1
  for f in vocals.fp16.onnx accompaniment.fp16.onnx; do
    [[ -f "$MODELS/spleeter/$f" ]] || { echo "解压后缺少 $f" >&2; exit 1; }
  done
  printf '  ✓ spleeter/vocals.fp16.onnx + accompaniment.fp16.onnx\n'
fi

echo "Demo audio"
fetch "qi-feng-le-zh.wav" \
  "$BASE/qi-feng-le-zh.wav" \
  "90a083c7d59699c47497e02f807a6c311d4fa0758c88ec64073efd2ff865f2c3" \
  "$SAMPLES/qi-feng-le-zh.wav"

echo
echo "模型与样例就绪："
du -sh "$MODELS" "$MODELS/spleeter" "$SAMPLES/qi-feng-le-zh.wav"
