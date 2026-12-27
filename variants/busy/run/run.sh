#!/bin/bash
# Whether light that blinks is seen as it is while the machine is busy, with the browser started in several ways.
# The first argument is where results go. It ends with 1 when one of them did not come to its end.
set -u
out="$1"; failed=0; mkdir -p "$out"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 420 "$@"; }
for way in as-it-is no-slimming still in-view once-more; do
  echo "=== $way"
  # Two that only take time from the others, beside four that look.
  busy=(); for n in 1 2; do perl -e 'alarm 420; 1 while 1' & busy+=("$!"); done
  looks=(); for n in 0 1 2 3; do limited node run/busy.ts "$way" "$n" "$out" > "$out/$way.$n.txt" 2>&1 & looks+=("$!"); done
  for n in 0 1 2 3; do wait "${looks[$n]}" || { echo "$way $n ended with $?"; failed=1; }; done
  kill "${busy[@]}" 2>/dev/null; wait "${busy[@]}" 2>/dev/null
  cat "$out/$way."[0-3].txt
done
echo "=== in short"
grep -h " wrong of " "$out"/*.txt
exit $failed
