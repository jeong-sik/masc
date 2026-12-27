#!/bin/bash
# Whether a test fails without what it is for. Runs in tools/design. The first argument is where results go.
set -u
out="$1"; failed=0
mkdir -p "$out"

# Runs one test as the engine is, and again with some of its words put back as they were.
without() {
  local file="$1" is="$2" was="$3" tests="$4" name="$5" kept=/tmp/kept.ts
  node --test --test-name-pattern="$name" "$tests" > "$out/with.txt" 2>&1; local passes=$?
  # A name that is in no test, and a test that is skipped, would pass as well.
  if [ $passes = 0 ] && grep -qE '^[^ ]+ pass 1$' "$out/with.txt"; then echo "passes: $name"; else echo "FAILS OR DID NOT RUN: $name"; tail -40 "$out/with.txt"; failed=1; fi
  cp "$file" "$kept"
  IS="$is" WAS="$was" node -e 'const fs = require("node:fs"), [, file] = process.argv, text = fs.readFileSync(file, "utf8"), { IS, WAS } = process.env; if (text.split(IS).length !== 2) throw new Error(`${file} does not have "${IS}" once`); fs.writeFileSync(file, text.replace(IS, () => WAS))' "$file" || failed=1
  if node --test --test-name-pattern="$name" "$tests" > "$out/without.txt" 2>&1; then echo "PASSES ALSO WITHOUT IT ($(uname))"; else echo "and fails without it: $(grep -m1 -A40 'AssertionError' "$out/without.txt" | tr '\n' ' ' | tr -s ' ' | cut -c1-900)"; fi
  cp "$kept" "$file"
}
echo "== the test, with what it is for and without it"
without src/studio.ts '      for (const frame of settledAt(job)) await see(frame)' '' test/drawn/specimen.test.ts 'the lines of a specimen stand the same in a frame'
exit $failed
