#!/bin/bash
# What a screen reader gets of 87 pages and of a page of cases, and what it costs. The first argument is where results go.
set -u
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 2300 node run/ears.ts "$1"
exit 0
