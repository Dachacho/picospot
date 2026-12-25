#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/PicoSpot.app"

echo "=== PicoSpot Performance Benchmark ==="
if [[ -d "$APP_PATH" ]]; then
    echo "App bundle size: $(du -sh "$APP_PATH" | awk '{print $1}')"
    echo "Binary size:     $(du -sh "$APP_PATH/Contents/MacOS/PicoSpot" | awk '{print $1}')"
else
    echo "dist/PicoSpot.app not found. Run ./scripts/build.sh release first."
fi

PID=$(pgrep -x PicoSpot || true)
if [[ -z "$PID" ]]; then
    echo "PicoSpot is not currently running. Launch dist/PicoSpot.app and re-run this script."
    exit 0
fi

echo "Running PID:     $PID"
echo ""
echo "--- ps (RSS & CPU) ---"
ps -o pid,rss,%cpu,etime,comm -p "$PID" | awk 'NR==1 {print $0} NR==2 {printf "%s  %.2f MB  %s%%  %s  %s\n", $1, $2/1024, $3, $4, $5}'

echo ""
echo "--- macOS Physical Footprint (vmmap/footprint) ---"
if command -v footprint >/dev/null 2>&1; then
    footprint "$PID" | grep -E "phys_footprint|dirty|swapped" || true
else
    echo "footprint tool not available; using ps RSS above."
fi

echo ""
echo "Targets (SPEC.md §6):"
echo "  Idle RAM:      <= 35 MB"
echo "  Streaming RAM: <= 45 MB"
echo "  Idle CPU:      <= 0.1%"
echo "  Bundle size:   <= 18 MB"
