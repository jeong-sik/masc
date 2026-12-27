#!/bin/bash
# What this engine and the one before the mends say of the edits that eight designs went through. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1500 node run/both.mjs "$out" > "$out/said-as-shown.txt" 2>&1; ended=$?
cut -c1-500 "$out/said-as-shown.txt" | head -500
exit $ended
