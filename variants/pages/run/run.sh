#!/bin/bash
# How long a drawing takes when so many of its pages are open at once. The first argument is where results go.
set -u
for n in 1 2 3 4 6; do
  mkdir -p "run/n$n" && cp -R serve.ts package.json tsconfig.json src data notices "run/n$n/"
  perl -pi -e 's/^const MOST_PAGES = .*$/const PAGES = '"$n"'/' "run/n$n/src/studio.ts"
  grep -q "^const PAGES = $n\$" "run/n$n/src/studio.ts" || { echo "the engine says elsewhere how many pages it opens"; exit 1; }
done
perl -e 'alarm shift; exec @ARGV or die "$!"' 900 node run/pages.ts 2>&1 | tee "$1/pages.txt"
exit "${PIPESTATUS[0]}"
