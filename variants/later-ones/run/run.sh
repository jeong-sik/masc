#!/bin/bash
# Whether photographs that a page lets come later are in every picture, before and after --disable-checker-imaging, and
# whether the test of it fails without that. Each round draws one page three times: with such photographs, with the same
# ones read in time, and with nothing said about it. All three have to look the same.
set -u
out="$1"; mkdir -p "$out" /tmp/same
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
cores="$(nproc 2>/dev/null || sysctl -n hw.ncpu)"; echo "$cores cores"
echo "=== the test, as the commit is"; limited 300 node --test --test-name-pattern='let come later|lets come later' test/page.test.ts 2>&1 | grep -E '^. (tests|pass|fail) |not ok|actual|expected' | head
echo "=== the test, without --disable-checker-imaging"
cp src/eyes/browser.ts /tmp/browser.ts; grep -v "'--disable-checker-imaging'," /tmp/browser.ts > src/eyes/browser.ts
limited 300 node --test --test-name-pattern='let come later|lets come later' test/page.test.ts 2>&1 | grep -E '^. (tests|pass|fail) |colours of drawing|^ *[+-] +' | head -20
cp /tmp/browser.ts src/eyes/browser.ts
limited 300 node run/same.ts bring || exit 1
rounds=()
round() {
  local began=$SECONDS i
  for ((i = 0; i < $2; i++)); do limited 240 node run/same.ts draw "$1" "$i/$2" "$out" > "$out/$1.$i.txt" 2>&1 & done; wait
  echo "== $1 took $((SECONDS - began)) s"; grep -h -v "browsers, 0 hung" "$out/$1".*.txt | cut -c1-300 | head; rounds+=("$1")
}
for one in flag.1 none.1 images.1 flag.2 none.2 images.2 flag.3 none.3 images.3 none.own images.own images.4 images.5; do [ $SECONDS -lt 1500 ] && round "$one" "$cores"; done
[ $SECONDS -lt 1500 ] && round flag.alone 1; [ $SECONDS -lt 1600 ] && round images.alone 1
node run/beside.mjs "${rounds[@]}" | cut -c1-420
limited 400 node run/same.ts tell "$out" /tmp/same/only.txt "${rounds[@]}" | sed -n '/^--- in short/,$p'
exit 0
