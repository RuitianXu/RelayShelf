#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=Scripts/common.sh
source "$SCRIPT_DIR/common.sh"
relayshelf_prepare_environment
SDK="$(relayshelf_select_sdk)"

mkdir -p "$ROOT/.build/icon"
ICONSET="$ROOT/.build/RelayShelf.iconset"
rm -rf "$ICONSET"
/usr/bin/xcrun swiftc -sdk "$SDK" "$SCRIPT_DIR/make_icon.swift" -o "$ROOT/.build/make_icon"
"$ROOT/.build/make_icon" "$ICONSET"
/usr/bin/iconutil -c icns "$ICONSET" -o "$ROOT/Resources/AppIcon.icns"
echo "Wrote Resources/AppIcon.icns"
