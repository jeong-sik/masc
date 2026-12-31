#!/bin/bash
# What a screen reader is told of the fields of a SwiftUI app, by the way in which they are given a name.
set -uo pipefail
out="$1"; mkdir -p "$out"
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
HOMEBREW_NO_AUTO_UPDATE=1 within 240 brew install xcodegen > "$out/brew.txt" 2>&1; log "xcodegen: $?"
xcrun simctl list devices available -j > "$out/devices.json"
phone=$(node -e '
  const all = Object.entries(JSON.parse(require("fs").readFileSync(process.argv[1])).devices).filter(([os]) => os.includes("iOS")).sort(([a], [b]) => a.localeCompare(b, "en", { numeric: true })).flatMap(([os, some]) => some.map(one => ({ os, ...one }))).reverse()
  const one = all.find(one => one.name.startsWith("iPhone"))
  console.log(one.udid, one.name.replaceAll(" ", "-"), one.os.split(".").at(-1))' "$out/devices.json"); set -- $phone; log "phone: $*"
( within 400 xcrun simctl boot "$1"; within 400 xcrun simctl bootstatus "$1" > "$out/boot.txt" 2>&1; log "phone is up: $?" ) & up=$!
mkdir -p /tmp/names; cp -R run/app run/tests run/project.yml /tmp/names/; cd /tmp/names || exit 1
xcodegen generate > "$out/xcodegen.txt" 2>&1; log "project: $?"
within 900 xcodebuild -project Names.xcodeproj -scheme Names -destination "id=$1" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO build-for-testing > "$out/built.txt" 2>&1; log "built: $?"
grep -nE "error:" "$out/built.txt" | sort -u | head -20
wait "$up"
within 900 xcodebuild -project Names.xcodeproj -scheme Names -destination "id=$1" -derivedDataPath /tmp/built CODE_SIGNING_ALLOWED=NO test-without-building > "$out/tested.txt" 2>&1; log "tested: $?"
cat "$out/names.txt" 2>/dev/null; grep -E "error:|Executed" "$out/tested.txt" | cut -c1-300 | head
log "ended"
