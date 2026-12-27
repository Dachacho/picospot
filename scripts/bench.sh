#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/PicoSpot.app"
SAMPLE_SECONDS="${SAMPLE_SECONDS:-60}"
ENFORCE_BUDGETS="${ENFORCE_BUDGETS:-1}"
SOLOIST_PID_PATH="${SOLOIST_PID_PATH:-$HOME/Library/Application Support/PicoSpot/soloist-data/soloist.pid}"

# SPEC.md §6 budgets
BUNDLE_BUDGET_KB=18432                    # 18 MB
RAM_BUDGET_BYTES=$((35 * 1024 * 1024))    # 35 MB
CPU_BUDGET_PERCENT=0.1                    # 0.1%

FAILURES=0
BUNDLE_KB=0
HAS_APP_BUNDLE=0
TOTAL_FOOTPRINT_BYTES=""
CPU_PERCENT="0.0"

cpu_seconds() {
    # macOS `ps -o cputime=` returns [[dd-]hh:]mm:ss.cc
    ps -o cputime= -p "$1" 2>/dev/null | awk '{
        gsub(/^[ \t]+|[ \t]+$/, "", $1)
        if ($1 == "") { printf "0.000\n"; exit }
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

combined_cpu_seconds() {
    local total="0" pid secs
    for pid in "$@"; do
        secs="$(cpu_seconds "$pid")"
        [[ -z "$secs" ]] && secs="0"
        total="$(awk -v a="$total" -v b="$secs" 'BEGIN { printf "%.3f", a + b }')"
    done
    printf '%s\n' "$total"
}

find_soloist_pid() {
    local app_pid="$1" candidate comm child
    if [[ -f "$SOLOIST_PID_PATH" ]]; then
        candidate="$(tr -d '[:space:]' < "$SOLOIST_PID_PATH" 2>/dev/null || true)"
        if [[ "$candidate" =~ ^[0-9]+$ ]] && kill -0 "$candidate" 2>/dev/null; then
            comm="$(ps -o comm= -p "$candidate" 2>/dev/null || true)"
            if [[ "$comm" == *soloist* ]]; then
                printf '%s\n' "$candidate"
                return 0
            fi
        fi
    fi
    # Fallback: look for a soloist child of PicoSpot.
    for child in $(pgrep -P "$app_pid" 2>/dev/null || true); do
        comm="$(ps -o comm= -p "$child" 2>/dev/null || true)"
        if [[ "$comm" == *soloist* ]]; then
            printf '%s\n' "$child"
            return 0
        fi
    done
    return 1
}

footprint_bytes() {
    local pid="$1"
    if ! command -v footprint >/dev/null 2>&1; then
        return 1
    fi
    footprint -f bytes -p "$pid" 2>/dev/null | awk '/phys_footprint:/ { print $2; exit }'
}

check_bundle_budget() {
    if [[ "$ENFORCE_BUDGETS" != "1" || "$HAS_APP_BUNDLE" != "1" ]]; then
        return 0
    fi
    if (( BUNDLE_KB > BUNDLE_BUDGET_KB )); then
        echo "[FAIL] Bundle size ${BUNDLE_KB} KB exceeds <= 18 MB (${BUNDLE_BUDGET_KB} KB)"
        FAILURES=$((FAILURES + 1))
    else
        echo "[PASS] Bundle size ${BUNDLE_KB} KB <= 18 MB (${BUNDLE_BUDGET_KB} KB)"
    fi
}

echo "=== PicoSpot Performance Benchmark ==="
if [[ -d "$APP_PATH" ]]; then
    HAS_APP_BUNDLE=1
    BUNDLE_KB=$(du -sk "$APP_PATH" | awk '{print $1}')
    echo "App bundle size: $(awk -v kb="$BUNDLE_KB" 'BEGIN { printf "%.1f MB", kb/1024 }')"
    echo "Binary size:     $(du -sk "$APP_PATH/Contents/MacOS/PicoSpot" | awk '{printf "%.1f MB", $1/1024}')"
else
    echo "dist/PicoSpot.app not found. Run ./scripts/build.sh release first."
fi

PID=$(pgrep -x PicoSpot || true)
if [[ -z "$PID" ]]; then
    echo "PicoSpot is not currently running. Launch dist/PicoSpot.app and re-run this script."
    if [[ "$ENFORCE_BUDGETS" == "1" ]]; then
        echo ""
        echo "--- Budget Enforcement (SPEC.md §6) ---"
        check_bundle_budget
        if (( FAILURES > 0 )); then
            exit 1
        fi
    fi
    exit 0
fi

# PicoSpot may have multiple PIDs in rare cases; use the first.
PID="${PID%%$'\n'*}"
SOLOIST_PID="$(find_soloist_pid "$PID" || true)"

ALL_PIDS=("$PID")
ALL_LABELS=("PicoSpot")
if [[ -n "$SOLOIST_PID" ]]; then
    ALL_PIDS+=("$SOLOIST_PID")
    ALL_LABELS+=("soloist")
fi
PIDS_CSV=$(IFS=,; echo "${ALL_PIDS[*]}")

echo "Running PID:     $PID"
if [[ -n "$SOLOIST_PID" ]]; then
    echo "Soloist PID:     $SOLOIST_PID"
else
    echo "Soloist PID:     (not found; measured PicoSpot only)"
fi
echo ""
echo "--- ps (RSS & lifetime CPU) ---"
ps -o pid,rss,%cpu,etime,comm -p "$PIDS_CSV" | awk 'NR==1 {print $0} NR>1 {printf "%s  %.2f MB  %s%%  %s  %s\n", $1, $2/1024, $3, $4, $5}'

TOTAL_RSS_KB=0
for pid in "${ALL_PIDS[@]}"; do
    rss="$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ' || true)"
    [[ -z "$rss" ]] && rss=0
    TOTAL_RSS_KB=$((TOTAL_RSS_KB + rss))
done
echo "Combined RSS:    $(awk -v kb="$TOTAL_RSS_KB" 'BEGIN { printf "%.2f MB", kb/1024 }') (PicoSpot + soloist)"

if command -v footprint >/dev/null 2>&1; then
    echo ""
    echo "--- macOS Physical Footprint (footprint) ---"
    TOTAL_FOOTPRINT_BYTES=0
    for i in "${!ALL_PIDS[@]}"; do
        pid="${ALL_PIDS[$i]}"
        label="${ALL_LABELS[$i]}"
        fp="$(footprint_bytes "$pid" || true)"
        if [[ -z "$fp" ]]; then
            echo "  [$label PID $pid] footprint unavailable"
            TOTAL_FOOTPRINT_BYTES=""
            continue
        fi
        echo "  [$label PID $pid] physical footprint: $(awk -v b="$fp" 'BEGIN { printf "%.2f MB", b/1048576 }')"
        if [[ -n "$TOTAL_FOOTPRINT_BYTES" ]]; then
            TOTAL_FOOTPRINT_BYTES=$((TOTAL_FOOTPRINT_BYTES + fp))
        fi
    done
    if [[ -n "$TOTAL_FOOTPRINT_BYTES" ]]; then
        echo "Combined physical footprint: $(awk -v b="$TOTAL_FOOTPRINT_BYTES" 'BEGIN { printf "%.2f MB", b/1048576 }') (PicoSpot + soloist)"
    fi
    for i in "${!ALL_PIDS[@]}"; do
        pid="${ALL_PIDS[$i]}"
        label="${ALL_LABELS[$i]}"
        footprint -p "$pid" 2>/dev/null | grep -E "phys_footprint:|dirty:|swapped:" | sed "s/^/  [$label] /" || true
    done
fi

CPU_START=$(combined_cpu_seconds "${ALL_PIDS[@]}")
sleep "$SAMPLE_SECONDS"
CPU_END=$(combined_cpu_seconds "${ALL_PIDS[@]}")
echo ""
echo "--- Idle CPU over ${SAMPLE_SECONDS}s (PicoSpot + soloist) ---"
CPU_PERCENT=$(awk -v start="$CPU_START" -v end="$CPU_END" -v secs="$SAMPLE_SECONDS" \
    'BEGIN { delta = end - start; if (delta < 0) delta = 0; printf "%.4f", (delta / secs) * 100 }')
awk -v start="$CPU_START" -v end="$CPU_END" -v secs="$SAMPLE_SECONDS" -v pct="$CPU_PERCENT" \
    'BEGIN { delta = end - start; if (delta < 0) delta = 0; printf "CPU: %.2f%% (%.3fs CPU time over %ss wall)\n", pct, delta, secs }'

echo ""
echo "Targets (SPEC.md §6):"
echo "  Idle RAM:      <= 35 MB physical footprint"
echo "  Streaming RAM: <= 45 MB physical footprint"
echo "  Idle CPU:      <= 0.1% over 60s with popover closed (SAMPLE_SECONDS=60)"
echo "  Bundle size:   <= 18 MB"

if [[ "$ENFORCE_BUDGETS" == "1" ]]; then
    echo ""
    echo "--- Budget Enforcement (SPEC.md §6) ---"
    check_bundle_budget

    if [[ -n "$TOTAL_FOOTPRINT_BYTES" ]]; then
        if (( TOTAL_FOOTPRINT_BYTES > RAM_BUDGET_BYTES )); then
            echo "[FAIL] Idle RAM $(awk -v b="$TOTAL_FOOTPRINT_BYTES" 'BEGIN { printf "%.2f MB", b/1048576 }') exceeds <= 35 MB"
            FAILURES=$((FAILURES + 1))
        else
            echo "[PASS] Idle RAM $(awk -v b="$TOTAL_FOOTPRINT_BYTES" 'BEGIN { printf "%.2f MB", b/1048576 }') <= 35 MB"
        fi
    else
        echo "[WARN] Physical footprint unavailable; skipping idle RAM budget check"
    fi

    if awk -v pct="$CPU_PERCENT" -v budget="$CPU_BUDGET_PERCENT" 'BEGIN { exit !(pct > budget) }'; then
        echo "[FAIL] Idle CPU ${CPU_PERCENT}% exceeds <= ${CPU_BUDGET_PERCENT}%"
        FAILURES=$((FAILURES + 1))
    else
        echo "[PASS] Idle CPU ${CPU_PERCENT}% <= ${CPU_BUDGET_PERCENT}%"
    fi

    if (( FAILURES > 0 )); then
        echo "Budget enforcement failed (${FAILURES} violation(s))."
        exit 1
    fi
fi
