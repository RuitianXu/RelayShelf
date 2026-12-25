#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=Scripts/common.sh
source "$SCRIPT_DIR/common.sh"
relayshelf_prepare_environment

APP="$ROOT/RelayShelf.app"
OUTPUT="$ROOT/.build/normal-smoke"
if [[ "$OUTPUT" != "$ROOT/.build/"* || "$OUTPUT" == "$ROOT/.build/" ]]; then
    echo "Refusing unexpected smoke output path: $OUTPUT" >&2
    exit 1
fi
if [[ ! -d "$APP" ]]; then
    "$SCRIPT_DIR/build_app.sh"
fi
if pgrep -x RelayShelf >/dev/null 2>&1; then
    echo "RelayShelf is already running. Quit it before running the isolated smoke check." >&2
    exit 1
fi

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
RELAYSHELF_DATA_DIRECTORY="$OUTPUT/data" \
RELAYSHELF_SMOKE_OUTPUT="$OUTPUT/smoke-report.json" \
    "$APP/Contents/MacOS/RelayShelf" > "$OUTPUT/stdout.log" 2>&1 &
PID=$!
for _ in $(seq 1 100); do
    if [[ -f "$OUTPUT/smoke-report.json" ]]; then
        break
    fi
    if ! kill -0 "$PID" 2>/dev/null; then
        break
    fi
    sleep 0.15
done
if [[ ! -f "$OUTPUT/smoke-report.json" ]]; then
    echo "Normal startup smoke check did not produce a report." >&2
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
    '"bundleIdentifier" : "com.relayshelf.RelayShelf"' \
    '"statusItemIsVisible" : true' \
    '"statusItemHasButton" : true' \
    '"statusItemHasImage" : true' \
    '"statusMenuHasQuit" : true' \
    '"visiblePanelCount" : 1' \
    '"dataDirectory" :'; do
    if ! grep -qF "$required" "$REPORT"; then
        echo "Normal startup smoke check is missing: $required" >&2
        cat "$REPORT" >&2
        exit 1
    fi
done
if ! grep -q '"edgeEventMonitorsInstalled" : true' "$REPORT"; then
    echo "The normal startup did not install mouse-only edge event monitors." >&2
    exit 1
fi
echo "Normal startup smoke check passed."
echo "Report: $REPORT"
grep -E '"idleCPUPercent"|"physicalFootprintBytes"|"idleSampleWallSeconds"' "$REPORT" || true
