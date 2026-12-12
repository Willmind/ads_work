#!/bin/zsh

set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
APP_NAME="$(/usr/bin/plutil -extract CFBundleName raw -o - "$PROJECT_DIR/Resources/Info.plist")"
EXECUTABLE_NAME="MixWebDeploy"
DIST_DIR="$PROJECT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
MODULE_CACHE_DIR="$PROJECT_DIR/.build/module-cache"

mkdir -p "$MODULE_CACHE_DIR"
# Swift Build 6.4 can report the deployment target as the linked SDK. That
# makes macOS draw the legacy toolbar instead of the system segmented picker.
build_flags=()
if [[ "$(swift build --help)" == *"Native Build System"* ]]; then
    build_flags=(--build-system native)
fi
SWIFTPM_MODULECACHE_OVERRIDE="$MODULE_CACHE_DIR" \
CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR" \
swift build "${build_flags[@]}" \
    --disable-sandbox \
    --scratch-path "$PROJECT_DIR/.build" \
    --package-path "$PROJECT_DIR" \
    -c release

mkdir -p "$DIST_DIR"
if [[ -d "$APP_DIR" ]]; then
    rm -rf "$APP_DIR"
fi

mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$PROJECT_DIR/.build/release/$EXECUTABLE_NAME" "$APP_DIR/Contents/MacOS/$EXECUTABLE_NAME"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

cp -R "$PROJECT_DIR/Shared/WebUI" "$APP_DIR/Contents/Resources/WebUI"
cp -R "$PROJECT_DIR/Resources/Packaging" "$APP_DIR/Contents/Resources/Packaging"
cp "$PROJECT_DIR/Resources/ServerUI/"* "$APP_DIR/Contents/Resources/WebUI/"

cp "$PROJECT_DIR/Resources/ShellUI/"* "$APP_DIR/Contents/Resources/WebUI/"

chmod 755 "$APP_DIR/Contents/MacOS/$EXECUTABLE_NAME"
codesign --force --deep --sign - "$APP_DIR"

echo "$APP_DIR"
