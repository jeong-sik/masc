#!/bin/bash
# Keeps what is remembered of drawings before and after invented edits. The first argument is where results go.
set -u
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 2300 node run/facts.ts "$1" 16 4
