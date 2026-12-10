#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

BUILD_FLAGS=(-c release --product NoteApp)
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

APP_DIR="$ROOT_DIR/build/Note.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/NoteApp"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
chmod +x "$APP_DIR/Contents/MacOS/NoteApp"

codesign --force --deep --sign - "$APP_DIR"

SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
echo "Bundled: $APP_DIR ($SIZE)"
