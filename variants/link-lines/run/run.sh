#!/bin/bash
# Sets one sentence with links in many ways on a simulator of the iPhone, and tells of each line where it lies. `run/old` names an older iOS, which comes second.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/lines /tmp/out; engine="$PWD"
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "begins"
within 300 xcrun simctl list devices available -j > "$out/devices.json"
udid=$(node -e '
  const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
  console.log((all.find(one => one.name === "iPhone 17e") ?? all.find(one => one.name === "iPhone 16e") ?? all[0]).udid)' "$out/devices.json"); log "phone: $udid"
( within 400 xcrun simctl boot "$udid"; within 400 xcrun simctl bootstatus "$udid" > "$out/boot.txt" 2>&1; log "phone is up: $?" ) & up=$!
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path); target="$(uname -m)-apple-ios18.0-simulator"; log "$sdk $(xcrun swiftc --version 2>&1 | head -1)"
checks=()
for file in run/swift/tries/T*.swift; do
  name=$(basename "$file" .swift)
  ( if within 200 xcrun --sdk iphonesimulator swiftc -typecheck -parse-as-library -swift-version 5 -target "$target" -sdk "$sdk" run/swift/all/*.swift "$file" > "/tmp/lines/$name.txt" 2>&1; then cp "$file" /tmp/lines/; else echo "left out: $(head -1 "$file")"; grep "error:" "/tmp/lines/$name.txt" | head -4; fi ) >> "$out/left-out.txt" &
  checks+=($!); [ $(( ${#checks[@]} % 4 )) -eq 0 ] && wait "${checks[@]}"
done
wait "${checks[@]}"; log "checked"; cat "$out/left-out.txt"
{ echo "import SwiftUI"; echo "@MainActor let tries: [(name: String, view: AnyView)] = ["; for file in /tmp/lines/T*.swift; do name=$(basename "$file" .swift); echo "  (\"${name#T} $(head -1 "$file" | cut -c4-)\", AnyView(Tries.t${name#T}())),"; done; echo "]"; } > /tmp/lines/All.swift
app=/tmp/Lines.app; mkdir -p $app
within 500 xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -target "$target" -sdk "$sdk" -o $app/Lines run/swift/all/*.swift run/swift/main/App.swift /tmp/lines/*.swift > "$out/built.txt" 2>&1; log "app: $?"; grep "error:" "$out/built.txt" | head -20
cat > $app/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Lines</string><key>CFBundleIdentifier</key><string>design.try.lines</string><key>CFBundleName</key><string>Lines</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string><key>LSRequiresIPhoneOS</key><true/><key>MinimumOSVersion</key><string>18.0</string><key>UIDeviceFamily</key><array><integer>1</integer></array><key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array><key>UILaunchScreen</key><dict/></dict></plist>
P
codesign -s - --force $app > "$out/signed.txt" 2>&1; log "signed: $?"
many=$(grep -c "AnyView(T" /tmp/lines/All.swift)
shown() {
  local phone="$1" called="$2" from
  within 200 xcrun simctl install "$phone" $app; log "installed on $called: $?"
  for from in 0 7 14 21; do
    [ "$from" -lt "$many" ] || continue
    SIMCTL_CHILD_FROM=$from within 200 xcrun simctl launch --terminate-running-process "$phone" design.try.lines >> "$out/launched.txt" 2>&1; log "launched from $from: $?"
    sleep 9; within 60 xcrun simctl io "$phone" screenshot "/tmp/lines/$called.$from.png" > /dev/null 2>&1
    sips -s format jpeg -s formatOptions 88 -Z 1500 "/tmp/lines/$called.$from.png" --out "$out/$called.$from.jpg" > /dev/null
  done
}
wait $up; shown "$udid" new
if [ -f run/old ]; then
  old=$(cat run/old)
  for turn in 1 2 3; do within 1200 xcodebuild -downloadPlatform iOS -buildVersion "$old" >> "$out/platform.txt" 2>&1; how=$?; log "iOS $old: $how"; [ $how -eq 0 ] && break; sleep 20; done
  runtime=$(xcrun simctl list runtimes | grep "iOS $old" | grep -o 'com.apple.CoreSimulator.SimRuntime[^ ]*' | head -1); log "$runtime"
  before=$(xcrun simctl create Old com.apple.CoreSimulator.SimDeviceType.iPhone-16e "$runtime"); log "older phone: $before"
  within 600 xcrun simctl boot "$before"; within 600 xcrun simctl bootstatus "$before" >> "$out/boot.txt" 2>&1; log "older phone is up: $?"
  shown "$before" old
fi
[ "$out" = /tmp/out ] || cp /tmp/out/lines.txt "$out/lines.txt"
log "ended"; cat "$out/lines.txt"
exit 0
