#!/bin/bash
# Font files for apps, made of many families one after the other, and each opened as an app opens it.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/fonts /tmp/made
within() { local most="$1"; shift; "$@" & local it=$!; ( sleep "$most"; kill -9 "$it" 2>/dev/null && echo "$(date +%T) stopped after ${most}s: $*" >> "$out/steps.txt" ) > /dev/null 2>&1 & local dog=$!; wait "$it"; local how=$?; kill "$dog" 2>/dev/null; return $how; }
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "begins"
( within 180 swiftc -O run/check.swift -o /tmp/check > "$out/compiled.txt" 2>&1; log "compiled: $?" ) & compiling=$!
within 600 node run/make.ts /tmp/fonts /tmp/made "$out" 2>&1 | tee "$out/made.txt"; log "made"
wait "$compiling"; within 120 /tmp/check /tmp/made "$out/list.json" > "$out/checked.txt" 2>&1; log "checked: $?"; tail -60 "$out/checked.txt"
