#!/bin/bash
# The test of what somebody touches, with the engine as it was before.
out="$1"; mkdir -p "$out"
timeout 300 node --test --test-timeout=200000 test/native-touched.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
grep -E "^(✖|# |ℹ )|not ok|AssertionError" "$out/tests.txt" | head -20; tail -60 "$out/tests.txt" | cut -c1-300
exit 0
