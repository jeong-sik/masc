#!/bin/bash
# Pages that do not begin at the left, each at a phone, a desk and a poster.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 400 "$@"; }
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"; echo "== $name"; mkdir -p "$out/$name"
  limited node cli.ts draw "$page" --frames 390,1440,1080x1350 --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done
