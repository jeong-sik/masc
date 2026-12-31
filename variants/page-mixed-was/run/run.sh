#!/bin/bash
# Thousands of made-up pages that say things of html and body, each as it is drawn and as it comes out in a site.
out="$1"; mkdir -p "$out"
sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk > "$out/fonts.txt" 2>&1; echo "fonts: $?"
for seed in $(cat run/seeds 2>/dev/null || echo 1 2 3 4); do timeout 900 node run/mixed.ts "$out" "$seed" > "$out/mixed.$seed.txt" 2>&1 & done; wait
for seed in $(cat run/seeds 2>/dev/null || echo 1 2 3 4); do echo "=== $seed"; cat "$out/mixed.$seed.txt"; done
exit 0
