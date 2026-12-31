#!/bin/bash
# The page in touched.html as a package of an app of Flutter, whose test touches everything that one can tick.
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
app=/tmp/app; FLUTTER="${FLUTTER:-3.50.4}"; export PATH="/tmp/flutter/bin:$PATH" CI=true
sdk() {
  curl -sSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_$FLUTTER-stable.tar.xz" | tar -xJ -C /tmp
  git config --global --add safe.directory /tmp/flutter; flutter config --no-analytics; flutter --version
}
( within 700 sdk > "$out/sdk-of-flutter.txt" 2>&1; log "Flutter: $? $(grep -m1 -E '^Flutter ' "$out/sdk-of-flutter.txt")" ) & tool=$!
made
wait $tool
mkdir -p $app; cp -R run/app/. $app/; cp "$out/turns.json" $app/
( cd $app && within 300 flutter pub get > "$out/packages.txt" 2>&1 ); log "packages: $?"; tail -3 "$out/packages.txt"
( cd $app && within 300 flutter analyze --no-pub > "$out/analyzed.txt" 2>&1 ); log "analyzed: $? $(tail -1 "$out/analyzed.txt")"
( cd $app && within 600 flutter test --no-pub test/touched_test.dart > "$out/tested.txt" 2>&1 ); log "tested: $?"
grep -E "^(told|begins|[^ ]+): |touches|EXCEPTION|Expected|Actual|All tests|Some tests|overflowed" "$out/tested.txt" | head -60; tail -30 "$out/tested.txt" | cut -c1-300
cp -R /tmp/released/touched/lib "$out/release"
log "ended"
