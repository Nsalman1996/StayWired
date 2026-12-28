#!/bin/zsh
# Builds both sides and runs the link test. Usage: run.sh <work folder>
cd "${0:a:h}"; T=$1; SDK=~/Library/Android/sdk; A="$T/BtProbe.app"
rm -rf $T; mkdir -p $T/c "$A/Contents/MacOS"
javac -nowarn -source 11 -target 11 -cp $SDK/platforms/android-36/android.jar -d $T/c staywired/BtProbe.java 2>&1 | grep error
$SDK/build-tools/36.0.0/d8 --min-api 31 --lib $SDK/platforms/android-36/android.jar --output $T/bt.jar $(find $T/c -name '*.class')
swiftc -swift-version 5 main.swift -o "$A/Contents/MacOS/BtProbe" 2>&1 | grep error:
plutil -create xml1 "$A/Contents/Info.plist"
for kv in "CFBundleIdentifier io.github.nsalman1996.staywired.btprobe" "CFBundleExecutable BtProbe" "CFBundlePackageType APPL" "NSBluetoothAlwaysUsageDescription Tests a Bluetooth link between StayWired and your phone."; do plutil -insert ${kv%% *} -string "${kv#* }" "$A/Contents/Info.plist"; done
codesign -f -s - "$A" 2>/dev/null
adb push -q $T/bt.jar /data/local/tmp/staywired-bt.jar
adb shell 'CLASSPATH=/data/local/tmp/staywired-bt.jar app_process / staywired.BtProbe' > $T/phone.log 2>&1 &
sleep 4; ch=$(adb shell dumpsys bluetooth_manager 2>/dev/null | tr -d '\r' | awk '/STATE_LISTENING/ && /StayWired/ && $5 > 0 {c=$5} END {print c}'); echo "phone channel: $ch"; [ -n "$ch" ] || exit 1; open --stdout $T/mac.log --stderr $T/mac.err "$A" --args $ch
for i in {1..52}; do sleep 1; pgrep -x BtProbe >/dev/null || break; done
sleep 1; echo "-- mac"; cat $T/mac.log; echo "-- phone"; head -15 $T/phone.log
