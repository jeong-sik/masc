#!/bin/bash
# Sets one sentence with links in many ways on a simulator of the iPhone, and tells how high each comes out: three lines of 24 are 72.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/out
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "begins"
within 300 xcrun simctl list devices available -j > "$out/devices.json"
udid=$(node -e '
  const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
  console.log((all.find(one => one.name === "iPhone 17e") ?? all.find(one => one.name === "iPhone 16e") ?? all[0]).udid)' "$out/devices.json"); log "phone: $udid"
( within 400 xcrun simctl boot "$udid"; within 400 xcrun simctl bootstatus "$udid" > "$out/boot.txt" 2>&1; log "phone is up: $?" ) & up=$!
within 500 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"
app=/tmp/Lines.app; mkdir -p $app /tmp/code
find /tmp/released/links/swift -name "*.swift" ! -name Package.swift -exec cp {} /tmp/code/ \;
find /tmp/released/links/swift -name "*.ttf" -exec cp {} $app/ \;
sed -i '' 's/Bundle\.module/Bundle.main/' /tmp/code/Theme.swift; log "$(ls /tmp/code $app | tr '\n' ' ')"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path); target="$(uname -m)-apple-ios18.0-simulator"
within 500 xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -target "$target" -sdk "$sdk" -o $app/Lines /tmp/code/*.swift run/swift/App.swift > "$out/built.txt" 2>&1; log "app: $?"; grep "error:" "$out/built.txt" | head -20
cat > $app/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Lines</string><key>CFBundleIdentifier</key><string>design.try.lines</string><key>CFBundleName</key><string>Lines</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string><key>LSRequiresIPhoneOS</key><true/><key>MinimumOSVersion</key><string>18.0</string><key>UIDeviceFamily</key><array><integer>1</integer></array><key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array><key>UILaunchScreen</key><dict/></dict></plist>
P
codesign -s - --force $app > "$out/signed.txt" 2>&1; log "signed: $?"
wait $up
within 200 xcrun simctl install "$udid" $app; log "installed: $?"
for from in 0 7; do
  SIMCTL_CHILD_FROM=$from within 200 xcrun simctl launch --terminate-running-process "$udid" design.try.lines >> "$out/launched.txt" 2>&1; log "launched from $from: $?"
  sleep 12; within 60 xcrun simctl io "$udid" screenshot "/tmp/$from.png" > /dev/null 2>&1
  sips -s format jpeg -s formatOptions 88 -Z 1500 "/tmp/$from.png" --out "$out/$from.jpg" > /dev/null
  [ -f "$out/lines.txt" ] || cp /tmp/out/lines.txt "$out/lines.txt"
done
log "ended"; sort -u "$out/lines.txt"
exit 0
