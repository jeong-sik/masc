#!/bin/bash
# How often a picture lacks something without the flag, with it, and with three things that could take its place. Twice
# as many programs as the machine has cores, since the test that saw it ran beside others. See often.ts.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
nproc 2>/dev/null || sysctl -n hw.ncpu
together() { local seconds="$1" one; shift; for one in "$@"; do limited $((seconds + 150)) node run/often.ts "$one" "$seconds" "$out" > "$out/$one.txt" 2>&1 & done; wait; for one in "$@"; do echo "=== $one"; head -16 "$out/$one.txt" | cut -c1-330; [ "$(wc -l < "$out/$one.txt")" -gt 16 ] && tail -1 "$out/$one.txt"; done; }
together 420 none.sheet.1 none.sheet.2 none.sheet.3 none.cases.1 none.cases.2 none.fold.1 flag.sheet.1 flag.cases.1
together 420 none.sheet.4 two.sheet.1 two.cases.1 long.sheet.1 long.cases.1 new.sheet.1 new.cases.1 flag.fold.1
echo "=== in short"; grep -h "^in short" "$out"/*.txt
exit 0
