#!/bin/bash
# What is seen of each design first. A folder whose name ends in -again is drawn anew instead.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 400 "$@"; }
for folder in run/designs/*/; do
  name="$(basename "$folder")"; mkdir -p "$out/$name"
  echo "== $name"
  asked=(--foundation "$folder/foundation.txt" --frames "$(cat "$folder/frames.txt")" --out "$out/$name" --fonts /tmp/fonts)
  [ -d "$folder/parts" ] && asked+=(--parts "$folder/parts")
  [ -d "$folder/pictures" ] && asked+=(--assets "$folder/pictures")
  case "$name" in
    *-again) limited node cli.ts draw "$folder/page.html" "${asked[@]}" 2>&1 | tee "$out/$name/report.txt" ;;
    *) limited node cli.ts look "$folder/page.html" --far "${asked[@]}" 2>&1 | tee "$out/$name/report.txt" ;;
  esac
done
for picture in "$out"/*/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done
