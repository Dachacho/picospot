#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-release}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_APP="$ROOT_DIR/dist/PicoSpot.app"

if [[ "$MODE" != "debug" && "$MODE" != "release" ]]; then
    echo "Usage: $0 [debug|release]"
    exit 1
fi

echo "==> [1/3] Building Rust core ($MODE)..."
if [[ "$MODE" == "release" ]]; then
    (cd "$ROOT_DIR/core" && cargo build --release)
else
    (cd "$ROOT_DIR/core" && cargo build)
fi

echo "==> [2/3] Building Swift AppKit shell ($MODE)..."
(cd "$ROOT_DIR/app" && swift build -c "$MODE")

echo "==> [3/3] Assembling $DIST_APP..."
rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS" "$DIST_APP/Contents/Resources"
cp "$ROOT_DIR/app/.build/$MODE/PicoSpot" "$DIST_APP/Contents/MacOS/PicoSpot"
cp "$ROOT_DIR/app/Resources/Info.plist" "$DIST_APP/Contents/Info.plist"

if [[ "$MODE" == "release" ]]; then
    strip -x "$DIST_APP/Contents/MacOS/PicoSpot" || true
fi

# Ad-hoc sign so macOS MediaPlayer / Keychain APIs work locally
codesign --force --deep --sign - "$DIST_APP"

BUNDLE_SIZE=$(du -sh "$DIST_APP" | awk '{print $1}')
echo "==> Done! Built $DIST_APP ($BUNDLE_SIZE)"
