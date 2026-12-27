#!/bin/bash
# How long a drawing takes with the check for lines through words, and how long it took before. The engine of before stands in run/before.
# The first argument is where results go.
set -u
out="$1"; mkdir -p "$out"
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1500 node run/time.ts 2>&1 | tee "$out/how-long.txt"
exit "${PIPESTATUS[0]}"
