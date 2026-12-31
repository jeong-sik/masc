#!/bin/bash
# Runs the tests of the engine again and again for 36 minutes. When a browser has not answered something for 40 s, it is written down what that is, and who still answers.
set -u
out="$1"; mkdir -p "$out"; export WAITS="$out/waits.txt"; : > "$WAITS"
if [ "$(uname)" = Linux ]; then sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"; fi
nproc; node run/watched.mjs || exit 1
node node_modules/typescript/bin/tsc -p . > "$out/types.txt" 2>&1; echo "types: $?"; head -20 "$out/types.txt"
until=$((SECONDS + 2160)); n=0
while [ $SECONDS -lt $until ]; do
  n=$((n + 1)); began=$SECONDS
  timeout 700 node --test 'test/**/*.test.ts' > "$out/suite-$n.txt" 2>&1; how=$?
  echo "suite $n: exit $how, $((SECONDS - began)) s, $(grep -E '^ℹ (pass|fail|cancelled) ' "$out/suite-$n.txt" | tr '\n' ' ')$(grep -c STANDSTILL "$WAITS") standstills so far" | tee -a "$out/suites.txt"
  grep -B1 "timed out after" "$out/suite-$n.txt" | grep ✖ | sort -u | tee -a "$out/suites.txt"
  gzip -f "$out/suite-$n.txt"
done
echo "== what stood still"; cut -c1-1200 "$WAITS"
