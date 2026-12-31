#!/bin/bash
# The colour of a few points of drawings with a symbol, on a page and in what an app is given of it.
out="$1"; mkdir -p "$out"
timeout 120 node run/points.ts 2>&1 | tee "$out/points.txt"
