#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
set -u
out="$1"
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"
  echo "== $name"
  foundation=(); [ -f "run/pages/$name.txt" ] && foundation=(--foundation "run/pages/$name.txt")
  mkdir -p "$out/$name"
  node cli.ts draw "$page" "${foundation[@]}" --frames 390,1440 --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done
