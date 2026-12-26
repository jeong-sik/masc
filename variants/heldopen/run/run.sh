#!/bin/bash
# Lays seven usual rows and the pages of models on the ground of a foundation. Of pages that run past the edge it keeps whether a remedy is told, and holds what is told against the page with that remedy in it.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 200 "$@"; }
rm -rf /tmp/drawn; limited node cli.ts draw run/rows.html --foundation run/foundation.txt --frames 390 --out /tmp/drawn --fonts /tmp/fonts 2>&1 | tee "$out/rows.txt" | head -20
cp /tmp/drawn/rows.390.webp /tmp/drawn/rows.outline.txt "$out/" 2>/dev/null
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"; rm -rf /tmp/drawn
  limited node cli.ts draw "$page" --foundation run/foundation.txt --frames 390,768,1440 --out /tmp/drawn --fonts /tmp/fonts > "$out/$name.txt" 2>&1 || echo "$name ended with $?"
  grep "the page runs" "$out/$name.txt" | sed "s/^/$name: /" | cut -c1-260
done | tee "$out/past.txt"
echo "past the edge: $(wc -l < "$out/past.txt"); with a remedy: $(grep -c "it fits with" "$out/past.txt")"
