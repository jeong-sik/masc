#!/bin/bash
# What two engines say of the same edits, where pages are made of parts. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1500 node run/both.mjs "$out" 40 > "$out/given-as-shown.txt" 2>&1; ended=$?
head -150 "$out/given-as-shown.txt" | cut -c1-400
echo ...
tail -12 "$out/given-as-shown.txt" | cut -c1-400
exit $ended
