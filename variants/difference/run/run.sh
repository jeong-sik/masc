#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
echo "== how exact the answers are"
limited 1500 node run/measure.ts "$out" 16 1 2>&1 | tee "$out/measure.txt"
echo "== the command line: an edit"
limited 200 node cli.ts differ run/pages/menu.html '[{"old":"padding:16px;box-shadow","new":"padding:28px;box-shadow"},{"remove":"e3"}]' --foundation run/pages/menu.txt --frames 390,1280 --fonts /tmp/fonts 2>&1 | tee "$out/cli-edit.txt"
echo "== the command line: another foundation, and nothing else"
sed 's/gap = 16px/gap = 28px/' run/pages/menu.txt > /tmp/after.txt
limited 200 node cli.ts differ run/pages/menu.html '[]' --foundation run/pages/menu.txt --after /tmp/after.txt --frames 390,1280 --fonts /tmp/fonts 2>&1 | tee "$out/cli-name.txt"
echo "== the command line: a page typed anew"
sed -e 's/<h1>Bread that takes two days/<p>Closed next week<\/p><h1>Bread that takes two nights/' run/pages/menu.html > /tmp/anew.html
limited 200 node cli.ts differ run/pages/menu.html /tmp/anew.html --foundation run/pages/menu.txt --frames 390,1280 --fonts /tmp/fonts 2>&1 | tee "$out/cli-anew.txt"
