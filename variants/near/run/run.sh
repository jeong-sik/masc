#!/bin/bash
# What a refused edit is told, beside what #64066 tells, and how often it leads to the right place. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 600 node run/near.mjs "$out" > "$out/near-as-shown.txt" 2>&1; ended=$?
cut -c1-400 "$out/near-as-shown.txt" | head -200
exit $ended
