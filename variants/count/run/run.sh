#!/bin/bash
# Plants every fault in every clean page and counts which are found. Three shares at once, each with its own fonts.
set -u
out="$1"; n=3
for i in $(seq 1 $n); do ( node scripts/planted.ts --out "$out/$i" --part "$i/$n" --fonts "/tmp/fonts$i" > "$out/part-$i.txt" 2>&1; echo "part $i ended with $? after ${SECONDS}s" ) & done; wait
for i in $(seq 1 $n); do echo "== part $i"; tail -5 "$out/part-$i.txt"; done
node scripts/planted.ts --out "$out/counted" $(for i in $(seq 1 $n); do echo --from "$out/$i"; done); echo "counting ended with $?"
