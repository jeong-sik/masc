#!/bin/bash
# Draws every design of the specimen for every foundation of run/foundations.
# The first argument is where results go.
set -u
out="$1"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 2100 "$@"; }
limited node run/draw.ts "$out" 2>&1 | tee "$out/log.txt"
for picture in "$out"/*/*.webp; do sips -s format png "$picture" --out "${picture%.webp}.png" > /dev/null 2>&1 && rm "$picture"; done
exit 0
