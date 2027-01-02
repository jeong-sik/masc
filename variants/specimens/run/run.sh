#!/bin/bash
# Draws some foundations that have no page, as a person would see them.
set -u
out="$1"; here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/.."
mkdir -p "$out/pictures" /tmp/drawn
for f in run/found/*.txt test/foundations/week-clock.txt test/foundations/tide-table.txt test/foundations/night-bus-map.txt; do name="$(basename "$f" .txt)"
  node cli.ts draw "$f" --frames 390,1440 --out "/tmp/drawn/$name" --fonts /tmp/fonts > "$out/$name.txt" 2>&1 || { echo "$name was not drawn"; tail -3 "$out/$name.txt"; }
  cp /tmp/drawn/$name/*.webp "$out/pictures/" 2>/dev/null || true
done
ls -la "$out/pictures"
