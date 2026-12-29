#!/bin/bash
# How long the engine on main (run/old) and this one take. The first argument is where results go.
set -u
perl -e 'alarm shift; exec @ARGV or die "$!"' 600 node run/pace.ts run/old 2>&1 | tee "$1/pace.txt"
exit "${PIPESTATUS[0]}"
