#!/bin/bash
# The whole suite as the check of a pull request runs it, with the same fonts on the machine.
out="$1"
sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"
node --test --test-timeout=900000 'test/**/*.test.ts' > "$out/tests.txt" 2>&1; echo "tests: $?"
sed -n '/failing tests:/,$p' "$out/tests.txt" | cut -c1-600 | head -80; grep -E "^ℹ (tests|pass|fail|skipped)" "$out/tests.txt"
exit 0
