#!/bin/bash
# Where the time of a drawing goes. The first argument is where results go.
set -u
out="$1"; came=0; limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
limited 400 node run/beside.ts 2>&1 | tee "$out/beside.txt"; [ "${PIPESTATUS[0]}" -eq 0 ] || came=1
node run/trace.mjs && limited 400 node run/where.ts "$out/trace.jsonl" "$out/profile" 2>&1 | tee "$out/where.txt"; [ "${PIPESTATUS[0]}" -eq 0 ] || came=1
node run/alone.mjs "$out/profile" 2>&1 | tee "$out/alone.txt"
rm -rf "${out:?}/profile"
exit "$came"
