#!/bin/bash
# Draws sixty-four pages with this engine, and counts what its notes on accessibility tell.
set -u
out="$1"; here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/.."; mkdir -p "$out/told"
draw() { page="$1"; out="$2"; name="$(basename "$page" .html)"; lang=ko; frames=390,1440
  case "$name" in *-pricing-*|*-energy-*) lang=en ;; esac
  case "$name" in *-poster-*) frames=1123x1587 ;; *-pills-*) frames=390 ;; esac
  node cli.ts draw "$page" --frames "$frames" --lang "$lang" --out "/tmp/drawn/$name" --fonts "/tmp/fonts" > "$out/told/$name.txt" 2>&1 || echo "$name was not drawn"; }
export -f draw; mkdir -p /tmp/drawn
draw "run/pages/plain-bakery-opus.html" "$out"
ls run/pages/*.html | xargs -P 4 -I{} bash -c 'draw "$1" "$2"' _ {} "$out"
cat "$out/told/plain-bakery-opus.txt"
echo "pages with a note on APCA: $(grep -l 'APCA' "$out"/told/*.txt | wc -l) of $(ls "$out"/told | wc -l)"
echo "pages with any note under a11y: $(grep -l '^a11y' "$out"/told/*.txt | wc -l)"
for what in 'APCA Lc' 'APCA contrast unmeasurable' 'no <main>' 'heading level skipped' 'no accessible label'; do echo "$what: $(grep -l "$what" "$out"/told/*.txt | wc -l) pages, $(cat "$out"/told/*.txt | grep -c "$what") lines"; done
grep -h -A6 '^a11y' "$out"/told/*.txt | sort | uniq -c | sort -rn | head -40
