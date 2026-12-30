#!/bin/bash
# The example pages as SwiftUI on a simulator of the iPhone: written, compiled, each shown as an app of its own, drawn at three widths and held against Chromium.
# `run/old` names an older iOS, which the runner has to fetch first.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/pages; PAGES="${PAGES:-tasteful-pills tasteful-bakery plain-energy tasteful-incident tasteful-pricing tasteful-brand tasteful-energy plain-essay photos desk}"
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
old=$(cat run/old 2>/dev/null)
phone() {
  local runtime device="iPhone 17e"
  if [ -n "$old" ]; then
    # On a machine that has just begun nothing answers for simulators yet.
    for turn in 1 2 3 4 5; do
      within 120 xcrun simctl list runtimes > /dev/null 2>&1
      within 1200 xcodebuild -downloadPlatform iOS -buildVersion "$old" >> "$out/platform.txt" 2>&1; how=$?; log "iOS $old: $how"; [ $how -eq 0 ] && break; sleep 20
    done
    runtime=$(xcrun simctl list runtimes | grep "iOS $old" | grep -o 'com.apple.CoreSimulator.SimRuntime[^ ]*' | head -1); device="iPhone 14"
  else
    runtime=$(xcrun simctl list runtimes | grep -o 'com.apple.CoreSimulator.SimRuntime.iOS[^ ]*' | sort -V | tail -1)
  fi
  xcrun simctl create Try "$device" "$runtime" > /tmp/udid 2> "$out/made.txt"; log "made: $? $(cat /tmp/udid) $device $runtime"
  within 400 xcrun simctl boot "$(cat /tmp/udid)"; within 400 xcrun simctl bootstatus "$(cat /tmp/udid)" > "$out/boot.txt" 2>&1; log "phone is up: $?"
}
log "begins"
phone & up=$!
within 600 node run/pages.eyes.ts /tmp/pages $PAGES 2>&1 | tee "$out/written.txt"; log "written"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
one() {
  local page="$1" at="/tmp/pages/$1" app="/tmp/pages/$1/Try.app"
  mkdir -p "$app" "$out/$page"
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>design.%s</string><key>CFBundleExecutable</key><string>Try</string><key>CFBundleName</key><string>Try</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>1</string><key>CFBundleVersion</key><string>1</string><key>LSRequiresIPhoneOS</key><true/><key>MinimumOSVersion</key><string>18.0</string><key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array><key>UILaunchScreen</key><dict/></dict></plist>' "$page" > "$app/Info.plist"
  cp "$at"/Fonts/* "$at"/Pictures/* "$app/" 2>/dev/null
  within 300 xcrun actool "$at/Design.xcassets" --compile "$app" --platform iphonesimulator --minimum-deployment-target 18.0 --target-device iphone --output-format human-readable-text > "$out/$page/actool.txt" 2>&1
  sed -i '' '/static let design = Bundle.module/d' "$at/Theme.swift"
  cp "$at"/*.swift "$at/was.json" "$at/screen.json" "$at/was.390.webp" "$at/lost.txt" "$out/$page/"
  within 600 xcrun --sdk iphonesimulator swiftc -sdk "$sdk" -target arm64-apple-ios18.0-simulator -Onone "$at"/*.swift run/check.swift -o "$app/Try" > "$out/$page/compiled.txt" 2>&1; log "$page compiled: $?"
}
all=(); for page in $PAGES; do one "$page" & all+=($!); done; wait "${all[@]}"; wait "$up"
udid=$(cat /tmp/udid)
for page in $PAGES; do
  within 90 xcrun simctl install "$udid" "/tmp/pages/$page/Try.app"; put=$?
  within 120 xcrun simctl launch --console-pty "$udid" "design.$page" > "$out/$page/drawn.txt" 2>&1; log "$page installed: $put, drawn: $?"
  data=$(xcrun simctl get_app_container "$udid" "design.$page" data 2>/dev/null); cp "$data"/Documents/* "$out/$page/" 2>/dev/null
  node run/compare.mjs "$out/$page" > "$out/$page/compared.txt" 2>&1
done
log "ended"
for page in $PAGES; do echo "=== $page"; grep -n "error" "$out/$page/compiled.txt" | head -20; tail -5 "$out/$page/drawn.txt"; cat "$out/$page/compared.txt"; done
exit 0
