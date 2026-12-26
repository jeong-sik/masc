#!/bin/bash
# What pages come to with other content. The first argument is where results go.
# It ends with 1 when a question got no answer.
set -u
out="$1"; failed=0; mkdir -p "$out"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 900 "$@"; }

echo "=== a shop with a form, and a long page of tables, on a desk and on a phone"
for look in "order 1440" "order 390" "incident 1440" "incident 390"; do
  set -- $look
  limited node run/ask.ts "$out" "run/pages/$1.html" "$2" 1 long short empty many large 2>&1 | tee "$out/$1.$2.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
done

echo "=== the command line, with a foundation"
for stress in long short large; do
  limited node cli.ts look run/pages/bakery.html --stress "$stress" --foundation run/pages/bakery.txt --frames '390,1440 dark' --fonts /tmp/fonts --out "$out" 2>&1 | tee "$out/bakery.$stress.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || failed=1
done

echo "=== the same page has no list, and has to say so"
for stress in empty many; do
  if limited node cli.ts look run/pages/bakery.html --stress "$stress" --foundation run/pages/bakery.txt --frames 390 --fonts /tmp/fonts --out "$out" 2>&1; then failed=1; fi
done

# Pictures that every program can open, where there is a tool for that.
if command -v sips > /dev/null; then for picture in "$out"/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done; fi
exit $failed
