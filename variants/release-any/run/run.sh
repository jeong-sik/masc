#!/bin/bash
# One whole release of the made-up order page.
set -uo pipefail
out="$1"; mkdir -p "$out"
timeout 240 node --test run/release.ts > "$out/released.txt" 2>&1; echo "released: $?"; tail -40 "$out/released.txt"
cp /tmp/released/*.tar /tmp/released/*.webp "$out/"
