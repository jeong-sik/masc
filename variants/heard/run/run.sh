#!/bin/bash
# What is told of 76 pages as they are heard, what that costs, and whether a drawing changes by it. The first argument is where results go.
set -u
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1700 node run/held.ts "$1"; echo "held ended with $?"
exit 0
