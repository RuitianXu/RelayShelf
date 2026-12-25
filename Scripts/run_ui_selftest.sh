#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=Scripts/common.sh
source "$SCRIPT_DIR/common.sh"
relayshelf_prepare_environment

APP="$ROOT/RelayShelf.app"
OUTPUT="$ROOT/.build/ui-selftest"
if [[ "$OUTPUT" != "$ROOT/.build/"* || "$OUTPUT" == "$ROOT/.build/" ]]; then
    echo "Refusing unexpected self-test output path: $OUTPUT" >&2
    exit 1
fi

if [[ ! -d "$APP" ]]; then
    "$SCRIPT_DIR/build_app.sh"
fi
if pgrep -x RelayShelf >/dev/null 2>&1; then
    echo "RelayShelf is already running. Quit it before running the isolated UI self-test." >&2
    exit 1
fi

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
"$APP/Contents/MacOS/RelayShelf" --ui-self-test "$OUTPUT" > "$OUTPUT/stdout.log" 2>&1 &
PID=$!
for _ in $(seq 1 160); do
    if [[ -f "$OUTPUT/ui-self-test-report.txt" ]]; then
        break
    fi
    if ! kill -0 "$PID" 2>/dev/null; then
        break
    fi
    sleep 0.25
done
if [[ ! -f "$OUTPUT/ui-self-test-report.txt" ]]; then
    echo "UI self-test did not produce a report within 40 seconds." >&2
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
    wait "$PID" 2>/dev/null || true
fi

grep -E '^passed:|^checks:|^\[FAIL\]' "$OUTPUT/ui-self-test-report.txt" || true
if ! grep -q '^passed: YES$' "$OUTPUT/ui-self-test-report.txt"; then
    echo "UI self-test reported one or more failures." >&2
    exit 1
fi
echo "UI self-test passed. Snapshots: $OUTPUT/screenshots"
