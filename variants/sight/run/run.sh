#!/bin/bash
# Whether the three new tests notice what they are for: each is run with the one source file as it is on main, where it is
# expected to fail. Letters were lost only now and then, so that one is tried three times, and on macOS it may miss it.
# The first argument is where results go. It ends with 1 when a test did not notice, but for the letters on macOS.
set -u
out="$1"; missed=0; mkdir -p "$out"
# as_it_was FILE TEST PATTERN TIMES
as_it_was() {
  local file="$1" test="$2" pattern="$3" times="$4" name noticed=0 n
  name="$(basename "$file" .ts)"
  rm -rf /tmp/before; cp -R . /tmp/before
  cmp -s "$file" "run/was/$name.ts" && { echo "$name: there is nothing to put back"; missed=1; return; }
  cp "run/was/$name.ts" "/tmp/before/$file"
  for n in $(seq "$times"); do
    (cd /tmp/before && node --test --test-timeout=600000 --test-name-pattern="$pattern" "$test") > "$out/$name.$n.txt" 2>&1 || noticed=$((noticed + 1))
    # A test that was not found would pass as well.
    grep -E '^. (tests|pass|fail) ' "$out/$name.$n.txt" | tr '\n' ' '; echo
    grep -m 3 -E 'was to be told|the lines without letters|^ *[+-] ' "$out/$name.$n.txt" | cut -c1-240
  done
  echo "=== $name as it is on main: the test failed in $noticed of $times"
  [ "$noticed" -gt 0 ] || { [ "$name" = browser ] && [ "$(uname)" = Darwin ]; } || missed=1
}
as_it_was src/eyes/ink.ts test/drawn/checks.test.ts 'each kind of damage is told by its name' 1
as_it_was src/stray.ts test/stray.test.ts 'given its own value again' 1
as_it_was src/eyes/browser.ts test/page.test.ts 'however far below' 3
exit $missed
