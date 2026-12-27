#!/bin/bash
# How often the first picture of a browser never comes, without and with the flag that is to blame. All at once, so that
# each way has the same busy machine. The tests start some 200 browsers, and one check in ten ran into its half hour.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
nproc 2>/dev/null || sysctl -n hw.ncpu
together() { local seconds="$1" one; shift; for one in "$@"; do limited $((seconds + 60)) node run/starts.mjs "$one" "$seconds" > "$out/$one.txt" 2>&1 & done; wait; for one in "$@"; do echo "=== $one"; head -12 "$out/$one.txt" | cut -c1-260; done; }
together 150 none-empty.1 none-empty.2 flag-empty.1 flag-empty.2
together 1300 none.1 none.2 none.3 flag.1
echo "=== in short"; grep -h "^in short" "$out"/*.txt
exit 0
