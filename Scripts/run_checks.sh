#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=Scripts/common.sh
source "$SCRIPT_DIR/common.sh"
relayshelf_prepare_environment
SDK="$(relayshelf_select_sdk)"

cd "$ROOT"
echo "== Swift Testing units =="
echo "Using SDK: $SDK"
/usr/bin/swift test --disable-sandbox --sdk "$SDK" 2>&1 | tee "$ROOT/.build/checks-test.log"

echo
echo "== Release app build and ad-hoc signature =="
"$SCRIPT_DIR/build_app.sh" 2>&1 | tee "$ROOT/.build/checks-build.log"

echo
echo "== Bundle and AppKit metadata checks =="
/usr/bin/plutil -lint "$ROOT/RelayShelf.app/Contents/Info.plist"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$ROOT/RelayShelf.app"
/usr/bin/file "$ROOT/RelayShelf.app/Contents/MacOS/RelayShelf"
/usr/bin/defaults read "$ROOT/RelayShelf.app/Contents/Info" CFBundleIdentifier
/usr/bin/defaults read "$ROOT/RelayShelf.app/Contents/Info" LSUIElement

echo
echo "== Normal startup smoke (menu bar, monitors, idle resources) =="
"$SCRIPT_DIR/run_smoke.sh"

echo
echo "== In-app two-display UI self-test =="
"$SCRIPT_DIR/run_ui_selftest.sh"

echo
echo "== Restart restores cards into the normal app =="
"$SCRIPT_DIR/run_restart_smoke.sh"

echo
echo "All checks passed."
