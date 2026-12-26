#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
set -u
out="$1"
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"
  echo "== $name"
  asked=()
  [ -f "run/pages/$name.txt" ] && asked+=(--foundation "run/pages/$name.txt")
  case "$name" in
    s*) asked+=(--foundation run/pages/bread.txt) ;;
    p*) asked+=(--foundation run/pages/bread.txt --parts run/parts) ;;
  esac
  mkdir -p "$out/$name"
  timeout 400 node cli.ts draw "$page" "${asked[@]}" --frames 390,1440 --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done
