#!/bin/bash
# The new test pages against the engine as it was before its mends. Five pages of the first test have to be amiss, and the test of pages that are too wide has to fail.
set -u
node --test --test-timeout=900000 test/drawn/checks.test.ts > "$1/checks.txt" 2>&1
grep -E "was to be told|^(✖|✔)" "$1/checks.txt" | cut -c1-260 | sort -u
