#!/bin/bash
# Lists that begin with the font of the machine, and families of Google Fonts by the names they had: what draws them and what is
# told. On Ubuntu 21 pages that load their fonts from Google Fonts are held against what an import makes of them too.
# The first argument is where results go. It ends with 1 when a part failed, or when something that it needs did not come.
set -u
out="$1"; failed=""; got="$(mktemp -d)"
part() { local name="$1" began=$SECONDS; shift; "$@" 2>&1 | tee "$out/$name.txt"; local ended="${PIPESTATUS[0]}"; echo "$name took $((SECONDS - began)) s"; [ "$ended" = 0 ] || failed="$failed $name"; }
missing() { echo "$1 did not come"; failed="$failed $1"; }

if command -v apt-get > /dev/null; then
  echo "== Hangul behind the font of a machine that has no Korean font"
  part boxes-bare node run/boxes.ts "$out" bare
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; missing fonts-noto-cjk; }
fi
echo "== and of one that has some"
part boxes-korean node run/boxes.ts "$out" korean
echo "== what is told, and which font draws an old name"
part lines node run/lines.ts "$out"

if command -v apt-get > /dev/null; then
  packages="$got/packages"; mkdir -p "$packages/playwright-core"
  # A package that is only taken out of its file runs nothing.
  (cd "$packages" && npm pack --silent --ignore-scripts playwright-core@1.61.1 > /dev/null && tar -xzf ./*.tgz -C playwright-core --strip-components=1) || missing playwright-core
  chrome="$(node --input-type=module -e 'import { findBrowser } from "./src/find-browser.ts"; console.log(await findBrowser(undefined))')"
  "$chrome" --version
  echo "== pages that load their fonts from Google Fonts"
  part original node run/original.mjs "$out" "$chrome" "$packages"
  echo "== the same, read and drawn with fonts that come by their names"
  part after node run/drawn.ts "$out" after
  echo "== how far each is from its original"
  part far node run/far.mjs "$out" "$chrome" "$packages"
  # What the pictures in side/ and close/ show is not needed twice.
  rm -f "$out"/original/*.png
fi
if [ -n "$failed" ]; then echo "== FAILED:$failed"; exit 1; fi
echo "== every part passed"
