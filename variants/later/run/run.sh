#!/bin/bash
# Whether a photograph that a page lets come later, <img decoding="async">, is in the picture without the flag
# --run-all-compositor-stages-before-draw, and whether --disable-checker-imaging or two frames of waiting bring it there.
# Four pages: such photographs, the same ones read in time, the same ones with nothing said about it, and one very large one.
set -u
out="$1"; mkdir -p "$out" /tmp/same
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
cores="$(nproc 2>/dev/null || sysctl -n hw.ncpu)"; echo "$cores cores"
limited 300 node run/same.ts bring || exit 1
rounds=()
round() {
  local began=$SECONDS i
  for ((i = 0; i < $2; i++)); do limited 240 node run/same.ts draw "$1" "$i/$2" "$out" > "$out/$1.$i.txt" 2>&1 & done; wait
  echo "== $1 took $((SECONDS - began)) s"; grep -h -v "browsers, 0 hung" "$out/$1".*.txt | cut -c1-300 | head; rounds+=("$1")
}
for one in flag.1 none.1 images.1 wait.1 flag.2 none.2 images.2 wait.2 none.own images.own none.3 flag.3; do [ $SECONDS -lt 1500 ] && round "$one" "$cores"; done
# One page at a time, so that the machine has nothing else to do.
[ $SECONDS -lt 1500 ] && round none.alone 1; [ $SECONDS -lt 1600 ] && round images.alone 1
limited 400 node run/same.ts tell "$out" /tmp/same/only.txt "${rounds[@]}"
exit 0
