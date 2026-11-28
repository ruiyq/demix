#!/usr/bin/env bash
#
# Downloads a prebuilt XcodeGen binary into Tools/.
# We can't use `brew install xcodegen` here: the current Bottle only exists for
# newer macOS versions, and building from source requires Xcode >= 15.3.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TOOLS="$ROOT/Tools"
mkdir -p "$TOOLS"

if [[ -x "$TOOLS/xcodegen" ]]; then
  echo "✓ $( "$TOOLS/xcodegen" --version 2>/dev/null || echo xcodegen )"
  exit 0
fi

for version in 2.48.0 2.46.0 2.45.4; do
  url="https://github.com/yonaskolb/XcodeGen/releases/download/${version}/xcodegen.zip"
  echo "↓ XcodeGen $version"
  if ! curl -fL --retry 2 --progress-bar -o "$TOOLS/xcodegen.zip" "$url"; then
    continue
  fi

  rm -rf "$TOOLS/xcodegen-extract"
  mkdir -p "$TOOLS/xcodegen-extract"
  unzip -q -o "$TOOLS/xcodegen.zip" -d "$TOOLS/xcodegen-extract"
  bin="$(find "$TOOLS/xcodegen-extract" -type f -name xcodegen | head -n 1)"
  if [[ -z "$bin" ]]; then
    continue
  fi
  chmod +x "$bin"
  if "$bin" --version >/dev/null 2>&1; then
    cp "$bin" "$TOOLS/xcodegen"
    chmod +x "$TOOLS/xcodegen"
    rm -rf "$TOOLS/xcodegen-extract" "$TOOLS/xcodegen.zip"
    echo "✓ XcodeGen $version installed at Tools/xcodegen"
    exit 0
  fi
done

echo "✗ Could not install a working XcodeGen binary." >&2
echo "  Install manually: https://github.com/yonaskolb/XcodeGen/releases" >&2
exit 1
