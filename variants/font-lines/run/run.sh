#!/bin/bash
# Lists that begin with the font of the machine, and families of Google Fonts by the names they had: what draws them and
# what is told. The first argument is where results go. It ends with 1 when something is told that is not so, or is not told.
set -u
if command -v apt-get > /dev/null; then sudo apt-get install -y -qq fonts-noto-cjk > /dev/null 2>&1; fi
node run/lines.ts "$1" 2>&1 | tee "$1/lines.txt"
exit "${PIPESTATUS[0]}"
