#!/bin/bash
# Plants every kind of damage in every right page and counts which are found. Four shares at once, each with its own fonts.
set -u
out="$1"; n=4
for i in $(seq 1 $n); do ( node scripts/planted.ts --out "$out/$i" --part "$i/$n" --fonts "/tmp/fonts$i" > "$out/part-$i.txt" 2>&1; echo "part $i ended with $? after ${SECONDS}s" ) & done; wait
for i in $(seq 1 $n); do echo "== part $i"; tail -5 "$out/part-$i.txt"; done
node scripts/planted.ts --out "$out/counted" $(for i in $(seq 1 $n); do echo --from "$out/$i"; done); ended=$?
echo "counting ended with $ended"; exit $ended
