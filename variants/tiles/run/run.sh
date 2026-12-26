#!/bin/bash
# Why letters are lost on some pictures, and why light seems to flash more often than it does: how many pieces of the
# page the browser had not painted when it drew, with the browser as the studio starts it and with other ways to start it.
# The first argument is where results go. It ends with 1 when a way did not come to its end.
set -u
out="$1"; failed=0; mkdir -p "$out"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 420 "$@"; }
for way in as-it-is one-thread once-more still no-wait new-surface second after-frames no-slimming; do
  limited node run/tiles.ts "$way" "$out" 2>&1 | tee -a "$out/tiles.txt"
  code="${PIPESTATUS[0]}"; [ "$code" = 0 ] || { echo "$way ended with $code" | tee -a "$out/tiles.txt"; failed=1; }
done
exit $failed
