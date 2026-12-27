#!/bin/bash
# The test of --disable-checker-imaging, six times with the flag and six times without it. With it all have to pass, and
# without it nearly all have to fail, else the test holds nothing.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
six() {
  local i passed=0
  for i in 1 2 3 4 5 6; do
    limited 200 node --test --test-name-pattern='lets come later' test/page.test.ts > "$out/$1.$i.txt" 2>&1 && passed=$((passed + 1))
    grep -E '^. (tests|pass|fail) |colours of drawing|^ *[+-] +|duration_ms' "$out/$1.$i.txt" | head -9 | tr '\n' ';' | tr -s ' ' | cut -c1-300; echo
  done
  echo "in short, $1: $passed of 6 passed"
}
six mended
cp src/eyes/browser.ts /tmp/browser.ts; grep -v "'--disable-checker-imaging'," /tmp/browser.ts > src/eyes/browser.ts
six without
cp /tmp/browser.ts src/eyes/browser.ts
exit 0
