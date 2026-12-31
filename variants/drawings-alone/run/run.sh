#!/bin/bash
# Every drawing of the example pages, put back into its place as a file of its own, against what the page shows there.
set -uo pipefail
out="$1"; mkdir -p "$out" /tmp/alone; engine="$PWD"
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
log "begins"
( cd /tmp/alone && printf '{"private":true,"type":"module"}' > package.json && timeout 200 npm install --no-audit --no-fund --ignore-scripts puppeteer-core > "$out/npm.txt" 2>&1; log "packages: $?" ) & packages=$!
timeout 500 node run/read.ts /tmp/alone/pages.json scripts/planted scripts/phone 2>&1 | tee "$out/read.txt"; log "read"
wait "$packages"
cp run/shoot.mjs /tmp/alone/shoot.mjs; ( cd /tmp/alone && timeout 400 node shoot.mjs "$out" /tmp/alone/pages.json ) 2>&1 | tee "$out/shot.txt"; log "shot"
timeout 200 node run/hold.ts "$out" 2>&1 | tee "$out/held.txt"; log "ended"
