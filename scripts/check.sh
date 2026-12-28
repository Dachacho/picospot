#!/usr/bin/env bash
set -euo pipefail

# Canonical verification gate for local development, agents, and CI.
#
# Usage:
#   ./scripts/check.sh                # Single build + full test suite + 100% mutation suite
#   ./scripts/check.sh --release      # Above + release .app build & <= 18 MB bundle budget
#   ./scripts/check.sh --release-only # Release .app build & <= 18 MB bundle budget only

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_PATH="$ROOT_DIR/dist/PicoSpot.app"
BUNDLE_BUDGET_KB=18432 # 18 MB (SPEC.md §6)

RUN_TESTS=1
RUN_RELEASE=0

for arg in "$@"; do
    case "$arg" in
        --release)
            RUN_RELEASE=1
            ;;
        --release-only)
            RUN_TESTS=0
            RUN_RELEASE=1
            ;;
        -h|--help)
            sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "Unknown option: $arg (use --release, --release-only, or --help)" >&2
            exit 2
            ;;
    esac
done

if (( RUN_TESTS == 1 )); then
    # mutate.sh compiles once into app/.build/mutate-schemata/, verifies the full
    # unfiltered test suite with PICOSPOT_MUTANT unset (100% original code), and
    # then executes all mutants in parallel.
    "$ROOT_DIR/scripts/mutate.sh"
fi

if (( RUN_RELEASE == 1 )); then
    "$ROOT_DIR/scripts/build.sh" release
    SIZE_KB=$(du -sk "$APP_PATH" | awk '{print $1}')
    SIZE_MB=$(awk -v kb="$SIZE_KB" 'BEGIN { printf "%.1f", kb / 1024 }')
    echo "Release bundle size: ${SIZE_MB} MB (${SIZE_KB} KB, budget <= 18 MB)"
    if (( SIZE_KB > BUNDLE_BUDGET_KB )); then
        echo "[FAIL] dist/PicoSpot.app exceeds 18 MB budget (${SIZE_KB} KB)" >&2
        exit 1
    fi
fi
