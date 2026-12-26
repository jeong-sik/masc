#!/bin/bash
# Draws the pages of those who design without the tool. Each folder has page.html and frames.txt.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 400 "$@"; }
for folder in run/designs/*/; do
  name="$(basename "$folder")"; mkdir -p "$out/$name"
  echo "== $name"
  limited node cli.ts draw "$folder/page.html" --frames "$(cat "$folder/frames.txt")" --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done
for picture in "$out"/*/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done
