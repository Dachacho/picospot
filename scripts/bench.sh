#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/PicoSpot.app"
SAMPLE_SECONDS="${SAMPLE_SECONDS:-5}"

cpu_seconds() {
    # macOS `ps -o cputime=` returns [[dd-]hh:]mm:ss.cc
    ps -o cputime= -p "$1" | awk '{
        gsub(/^[ \t]+|[ \t]+$/, "", $1)
        days = 0
        if (index($1, "-") > 0) {
            split($1, d, "-"); days = d[1]; $1 = d[2]
        }
        n = split($1, t, ":")
        if (n == 3) secs = t[1] * 3600 + t[2] * 60 + t[3]
        else if (n == 2) secs = t[1] * 60 + t[2]
        else secs = t[1]
        printf "%.3f\n", days * 86400 + secs
    }'
}

echo "=== PicoSpot Performance Benchmark ==="
if [[ -d "$APP_PATH" ]]; then
    echo "App bundle size: $(du -sk "$APP_PATH" | awk '{printf "%.1f MB", $1/1024}')"
    echo "Binary size:     $(du -sk "$APP_PATH/Contents/MacOS/PicoSpot" | awk '{printf "%.1f MB", $1/1024}')"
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
echo "--- ps (RSS & lifetime CPU) ---"
ps -o pid,rss,%cpu,etime,comm -p "$PID" | awk 'NR==1 {print $0} NR==2 {printf "%s  %.2f MB  %s%%  %s  %s\n", $1, $2/1024, $3, $4, $5}'

if command -v footprint >/dev/null 2>&1; then
    echo ""
    echo "--- macOS Physical Footprint (footprint) ---"
    footprint "$PID" 2>/dev/null | grep -E "phys_footprint|dirty|swapped" || true
fi

CPU_START=$(cpu_seconds "$PID")
sleep "$SAMPLE_SECONDS"
CPU_END=$(cpu_seconds "$PID")
echo ""
echo "--- Idle CPU over ${SAMPLE_SECONDS}s ---"
awk -v start="$CPU_START" -v end="$CPU_END" -v secs="$SAMPLE_SECONDS" \
    'BEGIN { delta = end - start; if (delta < 0) delta = 0; printf "CPU: %.2f%% (%.3fs CPU time over %ss wall)\n", (delta / secs) * 100, delta, secs }'

echo ""
echo "Targets (SPEC.md §6):"
echo "  Idle RAM:      <= 35 MB physical footprint"
echo "  Streaming RAM: <= 45 MB physical footprint"
echo "  Idle CPU:      <= 0.1% over 60s with popover closed (SAMPLE_SECONDS=60)"
echo "  Bundle size:   <= 18 MB"
