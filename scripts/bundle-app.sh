#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
MIN_VERSION="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
# Swift Build can pass the deployment target as both versions, opting AppKit into legacy UI.
BUILD_FLAGS=(-c release --product NoteApp --sdk "$(xcrun --sdk macosx --show-sdk-path)"
    -Xlinker -platform_version -Xlinker macos -Xlinker "$MIN_VERSION" -Xlinker "$SDK_VERSION")
if [[ -n "${SWIFT_BUILD_EXTRA_FLAGS:-}" ]]; then
    # shellcheck disable=SC2206
    BUILD_FLAGS+=(${SWIFT_BUILD_EXTRA_FLAGS})
fi

swift build "${BUILD_FLAGS[@]}"
BIN_DIR="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)"
BIN_PATH="$BIN_DIR/NoteApp"

if [[ ! -x "$BIN_PATH" ]]; then
    echo "error: built binary not found at $BIN_PATH" >&2
    exit 1
fi

LINKED_SDK="$(xcrun vtool -show-build "$BIN_PATH" | awk '$1 == "sdk" {print $2}')"
if [[ "$LINKED_SDK" != "$SDK_VERSION" ]]; then
    echo "error: linked macOS SDK $LINKED_SDK, expected $SDK_VERSION" >&2
    exit 1
fi

APP_DIR="$ROOT_DIR/build/Note.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/NoteApp"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/NoteApp"

codesign --force --deep --sign - "$APP_DIR"

SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
echo "Bundled: $APP_DIR ($SIZE)"
