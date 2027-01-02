#!/bin/bash
# The code of pages for apps and sites, for comparing two versions of the engine file by file.
out="$1"; mkdir -p "$out"
sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"
timeout 900 node --test run/release.ts > "$out/released.txt" 2>&1; echo "released: $?"
grep -E "files|STOPPED|✖" "$out/released.txt"
find "$out/code" -type f | wc -l
