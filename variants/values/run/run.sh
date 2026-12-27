#!/bin/bash
# What a refused edit is told of a page that was brought in, by its letters alone and by the values of its names too. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1500 node run/values.mjs "$out" > "$out/values-as-shown.txt" 2>&1; ended=$?
cut -c1-400 "$out/values-as-shown.txt" | head -200
exit $ended
