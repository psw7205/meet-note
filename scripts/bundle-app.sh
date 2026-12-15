#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
xcodebuild -project Note.xcodeproj -scheme Note -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath .build/xcode build

APP=.build/xcode/Build/Products/Release/Note.app
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
LINKED_SDK="$(xcrun vtool -show-build "$APP/Contents/MacOS/Note" | awk '$1 == "sdk" {print $2}' | LC_ALL=C sort -u)"
if [[ "$LINKED_SDK" != "$SDK_VERSION" ]]; then
    echo "error: linked macOS SDK $LINKED_SDK, expected $SDK_VERSION" >&2
    exit 1
fi

codesign --verify --deep --strict "$APP"
mkdir -p build
rm -rf build/Note.app
ditto "$APP" build/Note.app
touch build/Note.app
codesign --verify --deep --strict build/Note.app
echo "Bundled: build/Note.app (SDK $LINKED_SDK)"
