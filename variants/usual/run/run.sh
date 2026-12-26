#!/bin/bash
# Draws the pages of run/pages at two widths, and counts what they have in common.
set -eu
out="$1"; here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/.."
mkdir -p "$out/plain" "$out/tasteful" /tmp/drawn
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"; kind="${name%%-*}"; lang=ko
  case "$name" in *-pricing-*|*-energy-*) lang=en ;; esac
  node cli.ts draw "$page" --frames 390,1440 --lang "$lang" --out "/tmp/drawn/$name" --fonts /tmp/fonts > "$out/$kind/$name.txt" 2>&1 || { echo "$name was not drawn"; tail -3 "$out/$kind/$name.txt"; continue; }
  node run/slim.mjs "/tmp/drawn/$name/$name.json" "$out/$kind/$name.json"
  cp "/tmp/drawn/$name/$name.1440.glance.webp" "/tmp/drawn/$name/$name.390.glance.webp" "$out/$kind/"
done
for kind in plain tasteful; do echo "== $kind"; node scripts/usual.ts "$out/$kind" "models"; cp data/usual.json "$out/usual-$kind.json"; done
node run/count.mjs "$out/usual-plain.json" "$out/usual-tasteful.json"
