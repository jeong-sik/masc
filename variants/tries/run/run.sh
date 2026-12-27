#!/bin/bash
# Opens a draft as the board does when it is tried out, in three browsers, and presses all that can be pressed there.
# The first argument is where results go.
set -u
out="$1"
if [ "$(uname)" = Linux ]; then
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
fi
# A package that is only taken out of its file runs nothing.
(cd run && npm pack --silent --ignore-scripts playwright-core@1.61.1 > /dev/null && mkdir -p playwright-core && tar -xzf playwright-core-*.tgz -C playwright-core --strip-components=1) || { echo "playwright-core did not come"; exit 1; }
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
limited 300 node run/playwright-core/cli.js install webkit firefox > /tmp/browsers.log 2>&1 || tail -3 /tmp/browsers.log
if [ "$(uname)" = Linux ]; then sudo env "PATH=$PATH" node run/playwright-core/cli.js install-deps webkit firefox > /tmp/deps.log 2>&1 || tail -3 /tmp/deps.log; fi
limited 900 node run/tries.ts "$out"; echo "it ended with $?"
limited 300 node run/swipe.ts 2>&1 | tee "$out/swipe.txt"; echo "the swipes ended with ${PIPESTATUS[0]}"
exit 0
