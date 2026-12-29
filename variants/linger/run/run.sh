#!/bin/bash
# How long the program of a page lives on after its page is closed. The first argument is where results go.
set -u
perl -e 'alarm shift; exec @ARGV or die "$!"' 300 node run/linger.ts 2>&1 | tee "$1/linger.txt"
exit "${PIPESTATUS[0]}"
