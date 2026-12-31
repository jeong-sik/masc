#!/bin/bash
# The tests of the parts of a release for apps, on an engine from before a change of them.
out="$1"; mkdir -p "$out"
if [ "$(uname)" = Linux ]; then sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; fi
timeout 400 node --test --test-timeout=200000 test/native-parts.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
tail -60 "$out/tests.txt" | cut -c1-400
