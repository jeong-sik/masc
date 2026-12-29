#!/bin/bash
# How long a drawing takes when so many of its pages are open at once, and how much memory it holds. The first argument is where results go.
set -u
for n in 1 2 3 4; do
  mkdir -p "run/n$n" && cp -R serve.ts package.json tsconfig.json src data notices "run/n$n/"
  perl -pi -e 's/^export const PAGES = .*$/export const PAGES = '"$n"'/' "run/n$n/src/crew.ts"
  grep -q "^export const PAGES = $n\$" "run/n$n/src/crew.ts" || { echo "the engine says elsewhere how many pages it opens"; exit 1; }
  # What it holds is measured here, so nothing ends it for that.
  perl -pi -e 's/megabytes: 3_000 \* PAGES/megabytes: 60_000/' "run/n$n/src/serve/limits.ts"
  grep -q "megabytes: 60_000" "run/n$n/src/serve/limits.ts" || { echo "the engine says elsewhere how much it may hold"; exit 1; }
done
perl -e 'alarm shift; exec @ARGV or die "$!"' 900 node run/pages.ts 2>&1 | tee "$1/pages.txt"
exit "${PIPESTATUS[0]}"
