#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=Scripts/common.sh
source "$SCRIPT_DIR/common.sh"
relayshelf_prepare_environment
SDK="$(relayshelf_select_sdk)"

cd "$ROOT"
if [[ ! -f "$ROOT/Resources/AppIcon.icns" ]]; then
    "$SCRIPT_DIR/make_icon.sh"
fi

echo "Using SDK: $SDK"
/usr/bin/swift build \
    --package-path "$ROOT" \
    -c release \
    --product RelayShelf \
    --disable-sandbox \
    --sdk "$SDK"

BIN_DIR="$(/usr/bin/swift build \
    --package-path "$ROOT" \
    -c release \
    --show-bin-path \
    --disable-sandbox \
    --sdk "$SDK")"
EXECUTABLE="$BIN_DIR/RelayShelf"
if [[ ! -x "$EXECUTABLE" ]]; then
    echo "Built executable was not found at $EXECUTABLE" >&2
    exit 1
fi

APP="$ROOT/RelayShelf.app"
# This script only replaces its own generated bundle at the repository root.
if [[ "$APP" != "$ROOT/RelayShelf.app" || "$ROOT" != /* ]]; then
    echo "Refusing unexpected app output path: $APP" >&2
    exit 1
fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$EXECUTABLE" "$APP/Contents/MacOS/RelayShelf"
chmod 755 "$APP/Contents/MacOS/RelayShelf"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

/usr/bin/plutil -lint "$APP/Contents/Info.plist" >/dev/null
/usr/bin/codesign --force --sign - --timestamp=none --identifier com.relayshelf.RelayShelf "$APP" >/dev/null
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP" 2>&1

echo "Built $APP"
echo "Bundle identifier: com.relayshelf.RelayShelf"
echo "Version: 1.0.0"
echo "Double-click RelayShelf.app, or run: open '$APP'"
