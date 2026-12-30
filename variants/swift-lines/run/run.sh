#!/bin/bash
# How SwiftUI sets lines, next to Chromium with the same fonts.
set -euo pipefail
out="$1"; mkdir -p "$out" /tmp/fonts /tmp/drawn
sw_vers; swift --version 2>&1 | head -2
for page in tasteful-pills tasteful-essay tasteful-pricing; do
  node cli.ts draw "scripts/planted/$page.html" --frames 390 --fonts /tmp/fonts --out /tmp/drawn > /dev/null
done
ls -la /tmp/fonts | head -40
node run/lines.eyes.ts /tmp/fonts "$out/cases.json"
swiftc -O run/probe.swift -o /tmp/probe
/tmp/probe /tmp/fonts "$out/cases.json" | tee "$out/lines.txt"
