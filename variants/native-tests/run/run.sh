#!/bin/bash
# The tests of what a release has for apps, and those of a release that it could break.
out="$1"; mkdir -p "$out"
timeout 400 node --test --test-timeout=200000 test/native.test.ts test/release.test.ts test/unpacked.test.ts test/pageless.test.ts test/verdict.test.ts test/custom-fonts.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
grep -E "^(✖|# |ℹ )|not ok|AssertionError" "$out/tests.txt" | head -40; tail -80 "$out/tests.txt" | cut -c1-400
