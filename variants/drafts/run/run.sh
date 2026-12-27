#!/bin/bash
# Draws the pages of four arms, and counts what each has in common with many others and what is broken on it.
set -u
out="$1"; here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/.."
mkdir -p "$out/told" "$out/pictures" /tmp/drawn
draw() { page="$1"; out="$2"; name="$(basename "$page" .html)"; lang=ko; frames=390,1440
  case "$name" in *-pricing|*-energy) lang=en ;; plain-poster|tasteful-poster) frames=1123x1587 ;; *-poster) frames=1123x1588 ;; esac
  node cli.ts draw "$page" --frames "$frames" --lang "$lang" --out "/tmp/drawn/$name" --fonts "/tmp/fonts" > "$out/told/$name.txt" 2>&1 || { echo "$name was not drawn"; tail -3 "$out/told/$name.txt"; }
  cp /tmp/drawn/$name/*.glance.webp "$out/pictures/" 2>/dev/null || true; }
export -f draw
# The first one alone, so that the fonts folder is there before several want it.
draw "$(ls run/pages/*.html | head -1)" "$out"
ls run/pages/*.html | xargs -P 4 -I{} bash -c 'draw "$1" "$2"' _ {} "$out"
node run/count.ts /tmp/drawn | tee "$out/counted.txt"; cp /tmp/drawn/counted.json "$out/"
