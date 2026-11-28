#!/usr/bin/env bash
#
# Downloads the dexxdean HTDemucs FP16 CoreML package (~233 MB) and places it
# under App/Resources/Models/htdemucs/.
#
# Model card: https://huggingface.co/dexxdean/htdemucs-coreml
# License: MIT (model + original Demucs)
#
# huggingface.co is blocked on some networks here; hf-mirror is used by
# default. Override with HF_ENDPOINT=https://huggingface.co if it works for you.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PACKAGE_REL="HTDemucs_CoreML_FP16.mlpackage"
DEST="$ROOT/App/Resources/Models/htdemucs/$PACKAGE_REL"
BASE="${HF_ENDPOINT:-https://hf-mirror.com}/dexxdean/htdemucs-coreml/resolve/main/$PACKAGE_REL"

fetch() {
  local rel="$1" sha="$2" expected_size="$3"
  local dest="$DEST/$rel"
  local url="$BASE/$rel"
  if [[ -f "$dest" ]]; then
    local actual
    actual="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [[ "$actual" == "$sha" ]]; then
      printf '  ✓ %s (cached)\n' "$rel"
      return
    fi
  fi
  mkdir -p "$(dirname "$dest")"
  printf '  ↓ %s\n' "$rel"
  curl -fL --retry 3 --retry-delay 2 --progress-bar -o "$dest.part" "$url"
  local actual
  actual="$(shasum -a 256 "$dest.part" | awk '{print $1}')"
  if [[ "$actual" != "$sha" ]]; then
    rm -f "$dest.part"
    printf '校验失败：%s\n  期望 %s\n  实际 %s\n' "$rel" "$sha" "$actual" >&2
    exit 1
  fi
  mv "$dest.part" "$dest"
  [[ "$(stat -f%z "$dest")" == "$expected_size" ]] || {
    echo "✗ unexpected size: $rel" >&2
    exit 1
  }
}

if [[ -d "$DEST" ]] \
  && [[ -f "$DEST/Data/com.apple.CoreML/weights/weight.bin" ]] \
  && [[ -f "$DEST/Data/com.apple.CoreML/model.mlmodel" ]]; then
  echo "✓ HTDemucs package already present: $DEST"
  du -sh "$DEST"
  exit 0
fi

mkdir -p "$DEST/Data/com.apple.CoreML/weights"

echo "HTDemucs CoreML FP16 (dexxdean)"
fetch "Manifest.json" \
  "14606502456a841e914dd1231cefd357eaf4cf3e2e7323c939543ab49f661b4c" \
  617
fetch "Data/com.apple.CoreML/model.mlmodel" \
  "307ddf24af60111ba821d4ad6bf2d1d987d6531ca2f487b6a95ec16a16a9c644" \
  42887847
fetch "Data/com.apple.CoreML/weights/weight.bin" \
  "efab790ad07d93faeb5a19b6e1eedad8c37ad351563a891a153fce307811c099" \
  190099328

echo
echo "HTDemucs model ready:"
du -sh "$DEST"
