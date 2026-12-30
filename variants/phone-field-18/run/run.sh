#!/bin/bash
# Pages as SwiftUI on a simulator with an older iOS, by the script that the engine has for that.
# `run/old` names the iOS, which the runner has to fetch first. On a machine that has just begun nothing answers for simulators yet.
set -uo pipefail
out="$1"; mkdir -p "$out"; old=$(cat run/old)
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
say() { echo "$(date +%T) $*" | tee -a "$out/times.txt"; }
for turn in 1 2 3 4 5; do
  within 120 xcrun simctl list runtimes > /dev/null 2>&1
  within 1200 xcodebuild -downloadPlatform iOS -buildVersion "$old" >> "$out/platform.txt" 2>&1; how=$?; say "iOS $old: $how"; [ $how -eq 0 ] && break; sleep 20
done
# Without this the first start of a phone makes it, while everything waits.
xcrun simctl runtime list > "$out/runtimes.txt" 2>&1
runtime=$(xcrun simctl list runtimes | grep "iOS $old" | grep -o 'com.apple.CoreSimulator.SimRuntime[^ ]*' | head -1); say "$runtime"
within 1200 xcrun simctl runtime dyld_shared_cache update "$runtime" >> "$out/cache.txt" 2>&1; say "cache asked for: $?"
sleep 10; for turn in $(seq 1 120); do pgrep -f update_dyld_sim_shared_cache > /dev/null || break; sleep 5; done; say "nobody makes one any more"
node scripts/phone.ts --out "$out" --ios "$old" $(cat run/pages) 2>&1 | tee "$out/steps.txt"
say "ended"
for page in "$out"/*/; do echo "=== $(basename "$page")"; grep -n "error" "$page/compiled.txt" | head -20; cat "$page/compared.txt" 2>/dev/null; done
exit 0
