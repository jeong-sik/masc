#!/bin/bash
# The engine on main, the one with a page for each width, and this one, whose two pages share them. The first argument is where results go.
set -u
mkdir -p run/kept && cp -R serve.ts package.json tsconfig.json src data notices run/kept/
rounds=5; [ "$(uname)" = Darwin ] && rounds=11
perl -e 'alarm shift; exec @ARGV or die "$!"' 900 node run/turns.ts tasteful-pricing $rounds main=run/main each=run/two kept=run/kept 2>&1 | tee "$1/turns.txt"
exit "${PIPESTATUS[0]}"
