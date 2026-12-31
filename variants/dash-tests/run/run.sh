#!/bin/bash
# The tests of drawings, and how long a browser takes bends to be.
out="$1"
timeout 60 google-chrome --headless=new --no-sandbox --disable-gpu --dump-dom "file://$PWD/run/lengths.html" 2>/dev/null | sed -n '/<pre>/,/<\/pre>/p' | tee "$out/lengths.txt"
timeout 400 node --test --test-timeout=200000 test/native.test.ts test/native-drawn.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
sed -n '/failing tests:/,$p' "$out/tests.txt" | cut -c1-700 | head -60; grep -E "^ℹ (tests|pass|fail|skipped)" "$out/tests.txt"
exit 0
