#!/bin/bash
# What the comparison of two drawings is asked for beside the tests. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
echo "== the same edits, told by the engine on main and by this one"
limited 300 node run/both.ts "$out"; echo "ended with $?"
echo "== how exact the answers are: 288 of them, over invented pages with edits that nobody chose"
limited 1500 node run/measure.ts "$out" 16 1 2>&1 | tee "$out/measure.txt" | head -12
echo "== what it costs that a drawing can be compared"
limited 600 node run/cost.ts "$out" 2>&1 | tee "$out/cost.txt"
echo "== the command line"
limited 200 node cli.ts differ run/pages/menu.html '[{"old":"padding:16px;box-shadow","new":"padding:28px;box-shadow"},{"remove":"e3"}]' --foundation run/pages/menu.txt --frames 390,1440 --fonts /tmp/fonts 2>&1 | tee "$out/cli-edit.txt"
