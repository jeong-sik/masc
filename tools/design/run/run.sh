#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
set -u
out="$1"

# Each wall alone, and none of them: does the test see a script in a frame, and which wall stops it?
mkdir -p "$out/walls"
for walls in none flags policy; do
  rm -rf /tmp/walls && mkdir /tmp/walls && cp -R . /tmp/walls/
  case "$walls" in
    none) cp run/old/look.ts run/old/browser.ts /tmp/walls/src/eyes/ ;;
    flags) cp run/old/look.ts /tmp/walls/src/eyes/ ;;
    policy) cp run/old/browser.ts /tmp/walls/src/eyes/ ;;
  esac
  echo "== walls: $walls"
  (cd /tmp/walls && node --test --test-name-pattern 'no frame' test/walls.test.ts) > "$out/walls/$walls.txt" 2>&1
  grep -E '^. (pass|fail|skipped) |AssertionError|BrowserGone|ended \(|coloured|^\s+[0-9]+ !== 0' "$out/walls/$walls.txt" | head -8
done

for page in run/pages/*.html; do
  name="$(basename "$page" .html)"
  echo "== $name"
  foundation=(); [ -f "run/pages/$name.txt" ] && foundation=(--foundation "run/pages/$name.txt")
  mkdir -p "$out/$name"
  node cli.ts draw "$page" "${foundation[@]}" --frames 390,1440 --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done
