#!/bin/zsh
# Rebuilds the phone-side call helper. Needs a JDK and the Android SDK.
set -euo pipefail
cd "${0:a:h}/.."
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
platform="$sdk/platforms/android-36/android.jar"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
javac -nowarn -source 11 -target 11 -cp "$platform" -d "$work" android/audioswitch/*.java 2>/dev/null
"$sdk/build-tools/36.0.0/d8" --min-api 31 --lib "$platform" --output "$work/call-bridge.jar" "$work"/audioswitch/*.class
cp "$work/call-bridge.jar" Resources/call-bridge.jar
echo "Built Resources/call-bridge.jar"
