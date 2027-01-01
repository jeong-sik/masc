#!/bin/bash
# Pages as SwiftUI on a simulator of the iPhone, by the script that the engine has for that.
# `run/old` names an older iOS, which the runner has to fetch first. On a machine that has just begun nothing answers for simulators yet.
set -uo pipefail
out="$1"; mkdir -p "$out"; old=$(cat run/old 2>/dev/null)
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
if [ -n "$old" ]; then
  for turn in 1 2 3 4 5; do
    within 120 xcrun simctl list runtimes > /dev/null 2>&1
    within 1200 xcodebuild -downloadPlatform iOS -buildVersion "$old" >> "$out/platform.txt" 2>&1; how=$?; echo "$(date +%T) iOS $old: $how"; [ $how -eq 0 ] && break; sleep 20
  done
fi
echo "$(date +%T) begins"
# A page that this engine does not have yet is left out, and said so.
pages=(); for one in $(cat run/pages); do if [ -e "$one" ] || [ -e "scripts/phone/$one.html" ] || [ -e "scripts/planted/$one.html" ]; then pages+=("$one"); else echo "left out, since there is no such page here: $one" | tee -a "$out/left-out.txt"; fi; done
node scripts/phone.ts --out "$out" ${old:+--ios "$old"} "${pages[@]}" 2>&1 | tee "$out/steps.txt"
echo "$(date +%T) ended"
for page in "$out"/*/; do echo "=== $(basename "$page")"; grep -n "error" "$page/compiled.txt" | head -20; cat "$page/compared.txt" 2>/dev/null; done
exit 0
