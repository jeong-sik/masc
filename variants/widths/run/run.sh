#!/bin/bash
# How wide the letters of each face are at one size, after the faces are levelled. Ten digits, ten syllables and thirteen Latin letters at 50px on a screen of 1,000px.
set -u
out="$1"
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"; mkdir -p "$out/$name"
  node cli.ts draw "$page" --frames 1000 --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
  node run/measure.ts "$page"
done
