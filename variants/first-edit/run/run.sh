#!/bin/bash
# The first edits of an imported page: what the engine answers to each of them. The first argument is where results go.
set -u
out="$1"
if [ "$(uname)" = Linux ]; then
  # The pages are in Korean, and this system has no font for it.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; exit 1; }
fi
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1800 node run/first-edit.mjs "$out" > "$out/first-edit.txt" 2>&1; ended=$?
cut -c1-400 "$out/first-edit.txt" | head -100
exit $ended
