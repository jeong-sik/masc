#!/bin/bash
# Which points of a page come out otherwise when it is drawn twice.
set -u
for i in 1 2 3; do echo "=== browser $i"; perl -e 'alarm shift; exec @ARGV or die "$!"' 300 node run/twice.ts 2>&1 | tee -a "$1/twice.txt"; done
