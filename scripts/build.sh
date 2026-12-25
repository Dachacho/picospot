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
# Force relink so changes in libpicospot_core.a are always picked up.
rm -f "$ROOT_DIR/app/.build/$MODE/PicoSpot"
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

BUNDLE_KB=$(du -sk "$DIST_APP" | awk '{print $1}')
BINARY_KB=$(du -sk "$DIST_APP/Contents/MacOS/PicoSpot" | awk '{print $1}')
BUNDLE_SIZE=$(awk -v kb="$BUNDLE_KB" 'BEGIN { printf "%.1f MB", kb / 1024 }')
BINARY_SIZE=$(awk -v kb="$BINARY_KB" 'BEGIN { printf "%.1f MB", kb / 1024 }')
echo "==> Bundle size: $BUNDLE_SIZE (binary $BINARY_SIZE)"

if [[ "$MODE" == "release" && "$BUNDLE_KB" -gt 18432 ]]; then
    echo "error: release bundle exceeds the 18 MB budget (SPEC.md §6)" >&2
    exit 1
fi

echo "==> Done! Built $DIST_APP"
