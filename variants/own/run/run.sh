#!/bin/bash
# What this engine finds on the drafts of eight designs and on eight small pages, beside what the one of #64003 finds. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1500 node run/reports.mjs "$out" > "$out/own-as-shown.txt" 2>&1; ended=$?
cut -c1-400 "$out/own-as-shown.txt" | head -300
exit $ended
