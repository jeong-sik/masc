#!/bin/bash
# What a promise about the size of what is pressed says of a page with small things, and of the same page once they are mended. The first argument is where results go.
set -u
out="$1"
draw() { echo "== $1"; node cli.ts draw "run/$1.html" --foundation run/small.txt --frames 390,1440 --out "$out/$1" 2>&1; echo "ended with $?"; }
{ draw bakery; draw mended; } | tee "$out/told.txt"
grep -q 'keep touch >= 44px: ' "$out/told.txt" && grep -q 'promises kept: touch >= 44px' "$out/told.txt"
