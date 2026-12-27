#!/bin/bash
# What is told of a page whose promises were written in a wrong way, and of one whose colour was. The first argument is where results go.
set -u
out="$1"
draw() { echo "== $1"; node cli.ts draw run/bakery.html --foundation "run/$1.txt" --frames 390 --out "$out/$1" 2>&1; echo "ended with $?"; }
{ draw promises; draw colour; } | tee "$out/told.txt"
grep -q '"keep smallest text >= 14px" is not measured' "$out/told.txt" && [ -f "$out/promises/bakery.page.html" ] && [ ! -e "$out/colour/bakery.page.html" ]
