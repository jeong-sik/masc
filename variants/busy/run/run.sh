#!/bin/bash
# Whether light that blinks is seen as it is while the machine is busy, with pictures as they were taken until now and as
# they are taken now, and what stands at the edges of small pictures. The first argument is where results go. It ends with
# 1 when one of them did not come to its end, or when a picture was wrong as they are taken now.
set -u
out="$1"; failed=0; mkdir -p "$out"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 420 "$@"; }
for way in before now; do
  echo "=== $way"
  # Two that only take time from the others, beside four that look.
  busy=(); for n in 1 2; do perl -e 'alarm 420; 1 while 1' & busy+=("$!"); done
  looks=(); for n in 0 1 2 3; do limited node run/busy.ts "$way" "$n" "$out" > "$out/$way.$n.txt" 2>&1 & looks+=("$!"); done
  for n in 0 1 2 3; do wait "${looks[$n]}" || { echo "$way $n ended with $?"; failed=1; }; done
  kill "${busy[@]}" 2>/dev/null; wait "${busy[@]}" 2>/dev/null
  cat "$out/$way."[0-3].txt
done
echo "=== edges"
limited node run/edges.ts 2>&1 | tee "$out/edges.txt"
[ "${PIPESTATUS[0]}" = 0 ] || failed=1
echo "=== in short"
grep -h " wrong of " "$out"/*.txt
[ "$(grep -h "^now .*: 0 wrong of .* 0 of " "$out"/now.*.txt | wc -l | tr -d ' ')" = 4 ] || failed=1
exit $failed
