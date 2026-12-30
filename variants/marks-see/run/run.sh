#!/bin/bash
# The page of the test with things behind and beside others, as it is drawn and as its tree lays it, to look at.
out="$1"; mkdir -p "$out"
node run/see.ts "$out" > "$out/see.txt" 2>&1; echo "see: $?"; head -120 "$out/see.txt" | cut -c1-500
