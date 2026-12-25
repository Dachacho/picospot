#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-release}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_APP="$ROOT_DIR/dist/PicoSpot.app"

if [[ "$MODE" != "debug" && "$MODE" != "release" ]]; then
    echo "Usage: $0 [debug|release]"
    exit 1
fi

echo "==> [1/2] Building Swift AppKit shell ($MODE)..."
rm -f "$ROOT_DIR/app/.build/$MODE/PicoSpot"
(cd "$ROOT_DIR/app" && swift build -c "$MODE")

echo "==> [2/2] Assembling $DIST_APP..."
rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS" "$DIST_APP/Contents/Resources"
cp "$ROOT_DIR/app/.build/$MODE/PicoSpot" "$DIST_APP/Contents/MacOS/PicoSpot"
cp "$ROOT_DIR/app/Resources/Info.plist" "$DIST_APP/Contents/Info.plist"

if [[ "$MODE" == "release" ]]; then
    strip -x "$DIST_APP/Contents/MacOS/PicoSpot" || true
fi

# Ad-hoc sign so macOS MediaPlayer APIs work locally
codesign --force --deep --sign - "$DIST_APP"

BUNDLE_KB=$(du -sk "$DIST_APP" | awk '{print $1}')
BINARY_KB=$(du -sk "$DIST_APP/Contents/MacOS/PicoSpot" | awk '{print $1}')
BUNDLE_SIZE=$(awk -v kb="$BUNDLE_KB" 'BEGIN { printf "%.1f MB", kb / 1024 }')
BINARY_SIZE=$(awk -v kb="$BINARY_KB" 'BEGIN { printf "%.1f MB", kb / 1024 }')
echo "==> Bundle size: $BUNDLE_SIZE (binary $BINARY_SIZE)"

echo "==> Done! Built $DIST_APP"
