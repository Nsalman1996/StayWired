#!/bin/zsh
set -euo pipefail
cd "${0:a:h}"
arches=(--arch arm64 --arch x86_64)
swift build -c release $arches
bin="$(swift build -c release $arches --show-bin-path)/AudioSwitch"
app="build/Audio Switch.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/call-bridge.jar "$app/Contents/Resources/"
cp "$bin" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
plutil -replace CFBundleShortVersionString -string "$(plutil -extract version raw -o - package.json)" "$app/Contents/Info.plist"
strip -S -x "$app/Contents/MacOS/AudioSwitch"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
echo "Built $app"
