#!/bin/bash
# Where the time goes inside a page. The first argument is where results go.
set -u
perl -e 'alarm shift; exec @ARGV or die "$!"' 400 node run/inside.ts 2>&1 | tee "$1/inside.txt"
exit "${PIPESTATUS[0]}"
