#!/bin/bash
# Draws the 64 pages that models drew once more, reads them anew, and says where a page is read otherwise than its line in
# scripts/usual-pages.json says. That sample was read on macOS, so on Linux this also tells whether the system matters.
# The pages that people made are not here: they were read once, and only what was read of them is kept.
# The first argument is where results go. It ends with 1 when a page was not drawn. Other lines than before are told, and are no failure.
set -u
out="$1"; failed=0; mkdir -p "$out/plain" "$out/tasteful" /tmp/drawn
if [ "$(uname)" = Linux ]; then
  # Most pages are in Korean, and this system has no font for it.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; exit 1; }
fi
cp scripts/usual-pages.json /tmp/pages-before.json; cp data/usual.json /tmp/usual-before.json
for page in run/pages/*.html; do
  name="$(basename "$page" .html)"; kind="${name%%-*}"; lang=ko
  case "$name" in *-pricing-*|*-energy-*) lang=en ;; esac
  node cli.ts draw "$page" --frames 390,1440 --lang "$lang" --out "/tmp/drawn/$name" --fonts /tmp/fonts > "$out/$kind/$name.txt" 2>&1 \
    || { echo "$name was not drawn"; tail -3 "$out/$kind/$name.txt"; failed=1; continue; }
  mkdir -p "/tmp/read/$kind"; cp "/tmp/drawn/$name/$name.json" "/tmp/read/$kind/$name.json"
done
[ "$failed" = 0 ] || exit 1
node scripts/usual.ts ai /tmp/read/plain /tmp/read/tasteful || exit 1
cp scripts/usual-pages.json "$out/usual-pages.json"; cp data/usual.json "$out/usual.json"
node run/compare.mjs /tmp/pages-before.json /tmp/usual-before.json "$out"
