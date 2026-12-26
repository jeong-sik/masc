#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 400 "$@"; }
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"
  echo "== $name"
  asked=(--frames 390,1440)
  [ -f "run/pages/$name.txt" ] && asked+=(--foundation "run/pages/$name.txt")
  case "$name" in
    s*) asked+=(--foundation run/pages/bread.txt) ;;
    p*) asked+=(--foundation run/pages/bread.txt --parts run/parts) ;;
  esac
  mkdir -p "$out/$name"
  limited node cli.ts draw "$page" "${asked[@]}" --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done
