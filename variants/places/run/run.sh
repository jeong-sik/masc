#!/bin/bash
# Real drafts and small changes of them: where each change is said to be seen. The pictures are kept, so that the places can be drawn on them.
set -u
perl -e 'alarm shift; exec @ARGV or die "$!"' 1200 node run/show.ts "$1" 2>&1 | tee "$1/log.txt"
