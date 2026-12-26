#!/bin/bash
# On a page that moves with the scroll a line once had no letters on the picture where they are painted, and was told
# to be hidden in full. This counts how often that comes, and what of it is left with two other ways to draw.
# The first argument is where results go. It ends with 1 when a way to draw did not work.
set -u
out="$1"; failed=0; mkdir -p "$out"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 600 "$@"; }
for more in "" "--disable-threaded-compositing" "--disable-threaded-animation --disable-threaded-scrolling"; do
  limited node run/letters.ts "$out" 12 $more 2>&1 | tee -a "$out/letters.txt"; [ "${PIPESTATUS[0]}" = 0 ] || failed=1
done
exit $failed
