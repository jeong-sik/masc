#!/bin/bash
# Lays the pages of models and seven usual rows on the ground of a foundation, with three ways of breaking lines, and keeps what is told of them.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 200 "$@"; }
cp src/ground.ts /tmp/ground.ts
for way in zero words anywhere; do
  cp /tmp/ground.ts src/ground.ts
  case $way in
    words) perl -ni -e 'print unless /min-inline-size: 0/' src/ground.ts;;
    anywhere) perl -ni -e 's/overflow-wrap: break-word/overflow-wrap: anywhere/; print unless /min-inline-size: 0/' src/ground.ts;;
  esac
  echo "== $way"; grep -n "min-inline-size\|overflow-wrap" src/ground.ts
  mkdir -p "$out/$way"
  rm -rf /tmp/drawn; limited node cli.ts draw run/rows.html --foundation run/foundation.txt --frames 390 --out /tmp/drawn --fonts /tmp/fonts > "$out/$way/rows.txt" 2>&1
  cp /tmp/drawn/rows.390.webp "$out/$way/" 2>/dev/null; cp /tmp/drawn/rows.outline.txt "$out/$way/" 2>/dev/null
  for page in run/pages/*.html; do
    name="$(basename "$page" .html)"; rm -rf /tmp/drawn
    limited node cli.ts draw "$page" --foundation run/foundation.txt --frames 390,768,1440 --out /tmp/drawn --fonts /tmp/fonts > "$out/$way/$name.txt" 2>&1 || echo "$name ended with $?"
  done
done
cp /tmp/ground.ts src/ground.ts
