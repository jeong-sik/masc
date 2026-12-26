#!/bin/bash
# Draws every folder of run/designs. The first argument is where results go.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 400 "$@"; }
for folder in run/designs/*/; do
  name="$(basename "$folder")"
  echo "== $name"
  asked=(--foundation "$folder/foundation.txt" --frames "$(cat "$folder/frames.txt")")
  [ -d "$folder/parts" ] && asked+=(--parts "$folder/parts")
  [ -d "$folder/pictures" ] && asked+=(--assets "$folder/pictures")
  mkdir -p "$out/$name"
  limited node cli.ts draw "$folder/page.html" "${asked[@]}" --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done
for picture in "$out"/*/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done
