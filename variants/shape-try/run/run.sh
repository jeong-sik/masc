#!/bin/bash
# A few ways to cut a bar to round ends, on the screen of an iPhone.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/Try.app; log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
boot() {
  runtime=$(within 300 xcrun simctl list --json runtimes iOS | python3 -c 'import json,sys; a=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"]]; print(sorted(a, key=lambda r: [int(n) for n in r["version"].split(".")])[-1]["identifier"])')
  phone=$(within 300 xcrun simctl create Try com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime"); echo "$phone" > /tmp/phone; log "phone $phone $runtime"
  within 1200 xcrun simctl bootstatus "$phone" -b > /dev/null 2>&1; log "booted $?"
}
boot & booting=$!
sdk=$(within 600 xcrun --sdk iphonesimulator --show-sdk-path); log "sdk $sdk"
cat > /tmp/Try.app/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>design.try</string><key>CFBundleExecutable</key><string>Try</string><key>CFBundleName</key><string>Try</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>1</string><key>CFBundleVersion</key><string>1</string><key>LSRequiresIPhoneOS</key><true/><key>UILaunchScreen</key><dict/><key>MinimumOSVersion</key><string>18.0</string><key>UIDeviceFamily</key><array><integer>1</integer></array></dict></plist>
P
within 600 xcrun --sdk iphonesimulator swiftc -sdk "$sdk" -target arm64-apple-ios18.0-simulator run/swift/*.swift -o /tmp/Try.app/Try > "$out/compiled.txt" 2>&1; log "compiled $?"
wait "$booting"; phone=$(cat /tmp/phone)
within 240 xcrun simctl install "$phone" /tmp/Try.app; log "installed $?"
within 240 xcrun simctl launch "$phone" design.try; sleep 6
within 60 xcrun simctl io "$phone" screenshot "$out/bars.png"; log "shown $?"
grep -n "error" "$out/compiled.txt" | head
exit 0
