#!/bin/bash
# What a browser makes of the page of one test, so that the rest of that test can be tried without a browser.
out="$1"; mkdir -p "$out"
if [ "$(uname)" = Linux ]; then sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"; fi
node run/take.ts "$out"; echo "taken: $?"
