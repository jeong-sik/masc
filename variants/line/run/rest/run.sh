#!/bin/bash
# How pages come to rest that move by SVG, with the scroll, or by a name that leads nowhere; how they open;
# and what a calendar comes to with other content. On a Mac also where a state looks otherwise though nothing
# was read of it that is other. The first argument is where results go. It ends with 1 when a question got no
# answer, or when a page came out otherwise the second time.
set -u
out="$1"; failed=0; mkdir -p "$out/again"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 600 "$@"; }
# Pages of the boats go with a foundation.
with() { case "$1" in 06*|07*|09*) echo "--foundation run/pages/f.txt" ;; esac; }
ask() { limited node cli.ts "$@" --fonts /tmp/fonts 2>&1; }

for page in run/pages/0*.html; do
  name="$(basename "$page" .html)"; echo "=== $name, at rest"
  ask draw "$page" $(with "$name") --frames 390,1440 --out "$out" | tee "$out/$name.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
  ask draw "$page" $(with "$name") --frames 390,1440 --out "$out/again" > /dev/null
  for size in 390 1440; do
    if cmp "$out/$name.$size.webp" "$out/again/$name.$size.webp"; then echo "$name at $size: the same twice"; else failed=1; fi
  done
done
rm -r "$out/again"

for name in 01-ring 02-endless 03-scroll 05-names 06-scroll 07-trigger 09-smil; do
  echo "=== $name, how it opens"
  ask look "run/pages/$name.html" $(with "$name") --moments 0,400,800,1600 --frames 390,1440 --out "$out" | tee "$out/$name.moments.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
done

for stress in long short empty many large; do
  echo "=== 04-month, $stress"
  ask look run/pages/04-month.html --stress "$stress" --frames 390,1440 --out "$out" | tee "$out/04-month.$stress.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
done

if [ "$(uname)" = Darwin ]; then
  {
    limited node run/faint.ts run/pages/controls.html 390 hover open wrong focus
    limited node run/faint.ts run/pages/controls.html 1000 focus wrong hover checked disabled
    limited node run/faint.ts run/pages/hover.html 600x500 hover
  } 2>&1 | tee "$out/faint.txt"
fi

# Pictures that every program can open, where there is a tool for that.
if command -v sips > /dev/null; then for picture in "$out"/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done; fi
exit $failed
