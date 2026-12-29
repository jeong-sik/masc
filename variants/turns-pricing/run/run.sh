#!/bin/bash
# The engine on main, this one with two pages beside each other, the same without the flag against a standstill, and the
# same with one page at a time. The first argument is where results go.
set -u
for way in two plain one; do mkdir -p "run/$way" && cp -R serve.ts package.json tsconfig.json src data notices "run/$way/"; done
perl -pi -e "s/^  '--enable-features=BypassOutdatedSurfaceActivation',\$//" run/plain/src/eyes/browser.ts
grep -q "enable-features=Bypass" run/plain/src/eyes/browser.ts && { echo "the flag is still there"; exit 1; }
perl -pi -e 's/^export const PAGES = .*$/export const PAGES = 1/' run/one/src/crew.ts
grep -q '^export const PAGES = 1$' run/one/src/crew.ts || { echo "the number of pages is written otherwise"; exit 1; }
perl -e 'alarm shift; exec @ARGV or die "$!"' 600 node run/turns.ts tasteful-pricing 7 main=run/main two=run/two plain=run/plain one=run/one 2>&1 | tee "$1/turns.txt"
exit "${PIPESTATUS[0]}"
