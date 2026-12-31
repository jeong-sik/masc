#!/bin/bash
# The tests of what a release has for apps, and those of a release that it could break, with the fonts that the checks of a pull request have.
out="$1"; mkdir -p "$out"
if [ "$(uname)" = Linux ]; then sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"; fi
node run/lies.ts > "$out/lies.txt" 2>&1; echo "lies: $?"; head -40 "$out/lies.txt"
timeout 600 node --test --test-timeout=200000 test/native.test.ts test/native-parts.test.ts $(ls test/native-touched.test.ts 2>/dev/null) test/release.test.ts test/unpacked.test.ts test/pageless.test.ts test/verdict.test.ts test/custom-fonts.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
grep -E "^(✖|# |ℹ )|not ok|AssertionError" "$out/tests.txt" | head -40; tail -80 "$out/tests.txt" | cut -c1-400
