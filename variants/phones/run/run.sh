#!/bin/bash
# Takes the pictures of pages in the way of before and in the new one, and holds them against each other.
set -u
out="$1"
limited() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "$!"' "$s" "$@"; }
limited 1200 node run/ways.ts 2>&1; echo "== it ended with $?"
