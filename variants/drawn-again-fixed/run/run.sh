#!/bin/bash
# The new test of the drawings on this engine, and what this one makes of a symbol that draws itself.
set -uo pipefail
out="$1"; mkdir -p "$out"
timeout 60 node run/knot.ts 2>&1 | tail -4 | tee "$out/knot.txt"
cp run/native.test.ts test/native.test.ts
timeout 240 node --test --test-timeout=60000 --test-name-pattern='what is drawn again|a drawing|same drawing|drawings' test/native.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?" | tee -a "$out/tests.txt"
grep -E '^(✔|✖|ℹ (tests|pass|fail))' "$out/tests.txt" | head -30
