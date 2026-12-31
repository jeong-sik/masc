#!/bin/bash
# The tests of what a person changes by hand.
out="$1"; mkdir -p "$out"
timeout 400 node --test --test-timeout=120000 test/by-hand.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
grep -E "^(✖|# |ℹ )|not ok|AssertionError" "$out/tests.txt" | head -40; tail -60 "$out/tests.txt" | cut -c1-400
