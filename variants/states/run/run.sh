#!/bin/bash
# What pages look like in each state. The first argument is where results go.
# It ends with 1 when a question got no answer.
set -u
out="$1"; failed=0; mkdir -p "$out"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 900 "$@"; }
ALL="hover focus pressed open checked disabled wrong"

echo "=== every kind of control, wide and on a phone"
limited node run/ask.ts "$out" run/pages/controls.html 1000 1 $ALL 2>&1 | tee "$out/controls.1000.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
limited node run/ask.ts "$out" run/pages/controls.html 390 2 hover focus open wrong 2>&1 | tee "$out/controls.390.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
echo "=== a page with a form, written by a model"
limited node run/ask.ts "$out" run/pages/order.html 1440 1 $ALL 2>&1 | tee "$out/order.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
echo "=== a long page with many links and tables, for the time that it takes"
limited node run/ask.ts "$out" run/pages/incident.html 1440 1 $ALL 2>&1 | tee "$out/incident.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1

echo "=== the command line, with a foundation"
for state in hover focus; do
  limited node cli.ts look run/pages/bakery.html --state "$state" --foundation run/pages/bakery.txt --frames '390,1440 dark' --fonts /tmp/fonts --out "$out" 2>&1 | tee "$out/bakery.$state.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || failed=1
done
# A place that is not there ends with 1.
node cli.ts look run/pages/bakery.html --state hover --at e999 --frames 390 --fonts /tmp/fonts --out "$out" && { echo "e999 was found"; failed=1; }

# Pictures that every program can open, where there is a tool for that.
if command -v sips > /dev/null; then for picture in "$out"/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 || true; done; fi
exit $failed
