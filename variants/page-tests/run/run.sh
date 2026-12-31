#!/bin/bash
# The tests of what a release gives a site, with the fonts that the checks of a pull request have.
out="$1"; mkdir -p "$out"
sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"
timeout 700 node --test --test-timeout=200000 test/drawn/as-drawn.test.ts test/drawn/in-a-site.test.ts test/drawn/scope.test.ts test/drawn/specimen.test.ts test/components.test.ts test/elements.test.ts test/release.test.ts test/unpacked.test.ts test/pageless.test.ts test/carry.test.ts test/styles.test.ts test/native-parts.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
sed -n '/failing tests:/,$p' "$out/tests.txt" | cut -c1-1200 | head -160; grep -E "^ℹ (tests|pass|fail|skipped)" "$out/tests.txt"
exit 0
