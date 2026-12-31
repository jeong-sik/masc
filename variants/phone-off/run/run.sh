#!/bin/bash
# The page in touched.html as an app for iOS, in which a test of Xcode touches everything that one can tick.
set -uo pipefail
out="$1"; mkdir -p "$out"
# What watches the time must not hold the pipe that a command writes to: whoever reads that would wait for the whole time.
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
made() {
  within 240 node --test run/release.ts > "$out/released.txt" 2>&1; log "released: $?"
  within 120 node run/turns.ts "$out/turns.json" > "$out/turns.txt" 2>&1; log "turns: $? $(tail -1 "$out/turns.txt")"
  [ -d /tmp/released/touched ] && [ -s "$out/turns.json" ] || { log "nothing to touch"; cat "$out/released.txt" "$out/turns.txt" | tail -40; exit 1; }
  cp /tmp/released/touched.390.webp "$out/"; grep lost "$out/released.txt"
}
log "begins"
( HOMEBREW_NO_AUTO_UPDATE=1 within 240 brew install xcodegen > "$out/brew.txt" 2>&1; log "xcodegen: $?" ) & tool=$!
xcrun simctl list devices available -j > "$out/devices.json"
phone=$(node -e '
  const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
  const one = ["iPhone 17e", "iPhone 16e", "iPhone 14"].map(name => all.find(one => one.name === name)).find(Boolean) ?? all.find(one => one.name.startsWith("iPhone"))
  console.log(one.udid, one.name.replaceAll(" ", "-"), one.os.split(".").at(-1))' "$out/devices.json"); set -- $phone; log "phone: $*"
made
( within 400 xcrun simctl boot "$1"; within 400 xcrun simctl bootstatus "$1" > "$out/boot.txt" 2>&1; log "phone is up: $?" ) & up=$!
cp -R run/app run/tests run/project.yml /tmp/released/; cp "$out/turns.json" /tmp/released/tests/
wait "$tool"; cd /tmp/released || exit 1
xcodegen generate > "$out/xcodegen.txt" 2>&1; log "project: $?"
within 900 xcodebuild -project Touched.xcodeproj -scheme Touched -destination "id=$1" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO build-for-testing > "$out/built.txt" 2>&1; log "built: $?"
grep -nE "error:|warning:" "$out/built.txt" | sort -u | head -20
wait "$up"
within 900 xcodebuild -project Touched.xcodeproj -scheme Touched -destination "id=$1" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO test-without-building > "$out/tested.txt" 2>&1; log "tested: $?"
cat "$out/touched.txt" 2>/dev/null; grep -E "error:|Test Case|Executed" "$out/tested.txt" | cut -c1-300 | head -40
cp -R /tmp/released/touched "$out/release"; rm -rf "$out/release/fonts" "$out/release/pictures"
log "ended"
