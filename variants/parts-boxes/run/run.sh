#!/bin/bash
# The boxes of the pages that are built from parts, and the fonts that these wear.
out="$1"; mkdir -p "$out"
if [ "$(uname)" = Linux ]; then sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/apt.txt" 2>&1; echo "fonts: $?"; fi
node run/pages.boxes.ts "$out" $(cat run/pages) 2>&1 | tee "$out/steps.txt"
cp -R /tmp/design-fonts "$out/fonts"; du -sh "$out/fonts"
