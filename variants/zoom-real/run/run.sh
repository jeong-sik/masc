#!/bin/bash
# Lays pages over their pictures as the board does it, on screens that have their points by themselves. The first argument is where results go.
set -u
out="$1"
if [ "$(uname)" = Linux ]; then
  # Most pages are in Korean, and this system has no font for it.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
fi
# A package that is only taken out of its file runs nothing.
(cd run && npm pack --silent --ignore-scripts playwright-core@1.61.1 > /dev/null && mkdir -p playwright-core && tar -xzf playwright-core-*.tgz -C playwright-core --strip-components=1) || { echo "playwright-core did not come"; exit 1; }
# macOS has no timeout.
perl -e 'alarm shift; exec @ARGV or die "$!"' 1900 node run/real.ts "$out"; echo "real ended with $?"
# The other two browsers are brought from outside, and only this part needs them.
if perl -e 'alarm shift; exec @ARGV or die "$!"' 300 node run/playwright-core/cli.js install webkit firefox > /tmp/browsers.log 2>&1; then
  if [ "$(uname)" = Linux ]; then sudo env "PATH=$PATH" node run/playwright-core/cli.js install-deps webkit firefox > /tmp/deps.log 2>&1 || tail -3 /tmp/deps.log; fi
  perl -e 'alarm shift; exec @ARGV or die "$!"' 500 node run/real.ts "$out" others; echo "the others ended with $?"
else tail -3 /tmp/browsers.log; fi
exit 0
