#!/bin/bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/belgebul-clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="${TMPDIR:-/tmp}/belgebul-swift-cache"
xcrun swift build -c release --disable-sandbox -debug-info-format none
BIN_DIR="$(xcrun swift build -c release --show-bin-path --disable-sandbox)"
APP_DIR="$PROJECT_DIR/../BelgeBul.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/BelgeBul" "$APP_DIR/Contents/MacOS/BelgeBul"
cp "$PROJECT_DIR/scripts/Info.plist" "$APP_DIR/Contents/Info.plist"
if [ -f "$PROJECT_DIR/scripts/AppIcon.icns" ]; then
  cp "$PROJECT_DIR/scripts/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
/usr/bin/codesign --force --deep --sign - "$APP_DIR"
/usr/bin/codesign --verify --deep --strict "$APP_DIR"
printf 'Uygulama hazır: %s\n' "$APP_DIR"
