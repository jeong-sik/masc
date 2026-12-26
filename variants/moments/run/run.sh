#!/bin/bash
# How made-up pages open: one for each kind of movement. The first argument is where results go.
# It ends with 1 when a page that moves got no answer.
set -u
out="$1"; failed=0; mkdir -p "$out"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 600 "$@"; }
look() { limited node cli.ts look "$@" --foundation run/pages/f.txt --fonts /tmp/fonts --out "$out" 2>&1; }

for page in run/pages/*.html; do
  name="$(basename "$page" .html)"; started=$SECONDS
  echo "=== $name"
  look "$page" --moments 0,200,400,800,1600 --frames 390,1440 | tee "$out/$name.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
  echo "($name: $((SECONDS - started)) s for two widths)"
done

echo "=== one element that comes in, and one that stands still"
look run/pages/01-stagger.html --moments 0,300,600 --at e2 --frames 390 | tee "$out/one.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
look run/pages/14-reduced.html --moments 0 --at e4 --frames 390

echo "=== twelve instants, and one more"
look run/pages/04-several.html --moments 0,100,200,300,400,500,600,700,800,900,1000,2000 --frames '1440 dark' | tee "$out/twelve.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
look run/pages/04-several.html --moments 0,1,2,3,4,5,6,7,8,9,10,11,12 --frames 390 && failed=1

# Pictures that every program can open, where there is a tool for that.
if command -v sips > /dev/null; then for picture in "$out"/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done; fi
exit $failed
