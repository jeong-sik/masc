#!/bin/bash
# How SwiftUI sets lines, next to Chromium with the same fonts.
# Every part has a time of its own, so that what one leaves undone does not take the others with it.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/fonts /tmp/drawn
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "-- stopped after ${most}s: $*" ) & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "$(sw_vers -productVersion) $(swift --version 2>/dev/null | head -1)"
( within 180 swiftc -Onone run/probe.swift -o /tmp/probe 2>&1 | tail -20; log "compiled" ) & compiling=$!
for page in tasteful-pills tasteful-essay tasteful-pricing; do within 60 node cli.ts draw "scripts/planted/$page.html" --frames 390 --fonts /tmp/fonts --out /tmp/drawn > /dev/null; done
log "fonts here"
within 90 node run/lines.eyes.ts /tmp/fonts "$out/cases.json"
log "chromium read"
wait "$compiling"
for part in names heights breaks; do ( within 60 /tmp/probe /tmp/fonts "$out/cases.json" "$part" > "$out/$part.txt" 2>&1; log "$part ended" ) & done
wait
tail -n 400 "$out/names.txt" "$out/heights.txt" "$out/breaks.txt"
