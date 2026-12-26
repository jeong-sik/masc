#!/bin/bash
# Draws the first designs and the pages of models, and keeps what is told of them. Two engines run this and are held against each other.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 200 "$@"; }
kept() { mkdir -p "$out/$1"; cp /tmp/drawn/*.outline.txt "$out/$1/outline.txt" 2>/dev/null; if [ "$2" = all ]; then cp /tmp/drawn/*.webp "$out/$1/" 2>/dev/null; fi; }
for folder in run/designs/*/; do
  name="$(basename "$folder")"; rm -rf /tmp/drawn; mkdir -p "$out/$name"
  asked=(--foundation "$folder/foundation.txt" --frames "$(cat "$folder/frames.txt")" --out /tmp/drawn --fonts /tmp/fonts)
  [ -d "$folder/parts" ] && asked+=(--parts "$folder/parts")
  limited node cli.ts draw "$folder/page.html" "${asked[@]}" > "$out/$name/report.txt" 2>&1; echo "== $name ended with $?"
  kept "$name" all
done
for page in run/pages/*.html; do
  name="m-$(basename "$page" .html)"; rm -rf /tmp/drawn; mkdir -p "$out/$name"
  limited node cli.ts draw "$page" --frames 390,1440 --out /tmp/drawn --fonts /tmp/fonts > "$out/$name/report.txt" 2>&1; echo "== $name ended with $?"
  kept "$name" text
done
