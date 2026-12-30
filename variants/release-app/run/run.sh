#!/bin/bash
# Two releases of the engine in one app for iOS, built by Xcode and shown by the simulator.
set -uo pipefail
out="$1"; mkdir -p "$out"
# What watches the time must not hold the pipe that a command writes to: whoever reads that would wait for the whole time.
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "begins"; xcodebuild -version | tr '\n' ' '; all=()
( HOMEBREW_NO_AUTO_UPDATE=1 within 240 brew install xcodegen > "$out/brew.txt" 2>&1; log "xcodegen: $?" ) & tool=$!
# A phone of 390pt, as wide as the drawing.
xcrun simctl list devices available -j > "$out/devices.json"
phone=$(node -e '
  const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
  const one = ["iPhone 17e", "iPhone 16e", "iPhone 14", "iPhone 13", "iPhone 12"].map(name => all.find(one => one.name === name)).find(Boolean) ?? all.find(one => one.name.startsWith("iPhone"))
  console.log(one.udid, one.name.replaceAll(" ", "-"), one.os.split(".").at(-1))' "$out/devices.json"); set -- $phone; log "phone: $*"
within 240 node --test run/release.ts 2>&1 | tee "$out/released.txt"; log "released"
[ -n "$(ls /tmp/released/*.tar 2>/dev/null)" ] || { log "no release, so no app"; exit 1; }
( within 400 xcrun simctl boot "$1"; within 400 xcrun simctl bootstatus "$1" > "$out/boot.txt" 2>&1; log "phone is up: $?" ) & up=$!
cp /tmp/released/*.tar /tmp/released/*.webp "$out/"
cp -R run/app run/project.yml /tmp/released/
wait "$tool"; cd /tmp/released || exit 1
for one in oven-note slow-bread; do ( within 200 xcrun swift package --package-path "$one" --scratch-path "/tmp/spm-$one" describe > "$out/$one.package.txt" 2>&1; log "$one is a package: $?" ) & all+=($!); done; wait "${all[@]}"
xcodegen generate > "$out/xcodegen.txt" 2>&1; log "project: $?"
within 900 xcodebuild -project SlowBread.xcodeproj -scheme SlowBread -destination "id=$1" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO build > "$out/built.txt" 2>&1; log "built: $?"
rg -n "error:|warning:" "$out/built.txt" 2>/dev/null | sort -u | head -40 || grep -nE "error:|warning:" "$out/built.txt" | sort -u | head -40
wait "$up"
app=/tmp/built/Build/Products/Debug-iphonesimulator/SlowBread.app; find "$app" -maxdepth 2 | head -40
within 120 xcrun simctl install "$1" "$app"; log "installed: $?"
id=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
for what in "oven-note top" "oven-note bottom" "slow-bread top" "slow-bread bottom"; do
  within 60 xcrun simctl launch --terminate-running-process "$1" "$id" $what; sleep 6
  within 60 xcrun simctl io "$1" screenshot "$out/${what/ /.}.png" 2>&1 | tail -1
done
log "ended"; tail -15 "$out/built.txt"
