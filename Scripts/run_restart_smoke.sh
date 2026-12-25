#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=Scripts/common.sh
source "$SCRIPT_DIR/common.sh"
relayshelf_prepare_environment

APP="$ROOT/RelayShelf.app"
OUTPUT="$ROOT/.build/restart-smoke"
if [[ "$OUTPUT" != "$ROOT/.build/"* || "$OUTPUT" == "$ROOT/.build/" ]]; then
    echo "Refusing unexpected restart-smoke output path: $OUTPUT" >&2
    exit 1
fi
if pgrep -x RelayShelf >/dev/null 2>&1; then
    echo "RelayShelf is already running. Quit it before running the restart smoke check." >&2
    exit 1
fi

# Use the store left by the latest UI self-test, which contains real fixture
# cards and RelayShelf-managed image copies. Never copy into the real user data
# directory: RELAYSHELF_DATA_DIRECTORY below is a project-local test override.
STORE="$(ls -td "$ROOT/.build/ui-selftest"/TestRun-*/Store 2>/dev/null | head -1 || true)"
if [[ -z "$STORE" || ! -f "$STORE/shelf.json" ]]; then
    echo "Run Scripts/run_ui_selftest.sh before the restart smoke check." >&2
    exit 1
fi
rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
cp -R "$STORE" "$OUTPUT/data"

RELAYSHELF_DATA_DIRECTORY="$OUTPUT/data" \
RELAYSHELF_SMOKE_OUTPUT="$OUTPUT/smoke-report.json" \
    "$APP/Contents/MacOS/RelayShelf" > "$OUTPUT/stdout.log" 2>&1 &
PID=$!
for _ in $(seq 1 160); do
    if [[ -f "$OUTPUT/smoke-report.json" ]]; then
        break
    fi
    if ! kill -0 "$PID" 2>/dev/null; then
        break
    fi
    sleep 0.15
done
if [[ ! -f "$OUTPUT/smoke-report.json" ]]; then
    echo "Restart smoke check did not produce a report." >&2
    kill -TERM "$PID" 2>/dev/null || true
    exit 1
fi
for _ in $(seq 1 30); do
    if ! kill -0 "$PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if kill -0 "$PID" 2>/dev/null; then
    kill -TERM "$PID" 2>/dev/null || true
fi

REPORT="$OUTPUT/smoke-report.json"
for required in \
    '"itemCount" : 9' \
    '"displayedItems" : 9' \
    '"header" : "9 项"'; do
    if ! grep -qF "$required" "$REPORT"; then
        echo "Restart smoke check is missing: $required" >&2
        cat "$REPORT" >&2
        exit 1
    fi
done
echo "Restart smoke check passed: 9 cards restored into the normal app's visible panel."
echo "Report: $REPORT"
