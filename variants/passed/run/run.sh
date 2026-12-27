#!/bin/bash
# Whether pictures still have all of their words with the mend, and whether those without both flags lack them now and
# then, which shows that this would find it. Two programs for each way, all at once. See passed.ts.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
if [ "$(uname)" = Linux ]; then { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log; fi
nproc 2>/dev/null || sysctl -n hw.ncpu
limited 400 node run/passed.ts first.1 1 "$out" 2>&1 | cut -c1-400 || exit 1
all=(mended.1 mended.2 main.1 none.1 none.2 mended.3)
for one in "${all[@]}"; do limited 1200 node run/passed.ts "$one" 1000 "$out" > "$out/$one.txt" 2>&1 & done; wait
for one in "${all[@]}"; do echo "=== $one"; head -14 "$out/$one.txt" | cut -c1-260; done
echo "=== in short"; grep -h "^in short" "$out"/*.txt | cut -c1-600
exit 0
