#!/bin/bash
# What a release has to show beside the tests: that the new ones find the faults
# of main, that whole releases come out as their drawings, also with React itself,
# and that React can change what stands in the elements of one.
# Runs in tools/design. The first argument is where results go.
set -u
out="$1"; failed=0; site=/tmp/site
mkdir -p "$out"; rm -rf "$site" && mkdir "$site"

echo "== 1. the new tests on the engine of main: these find the faults"
rm -rf /tmp/before && cp -R . /tmp/before && cp -R run/before/. /tmp/before/
(cd /tmp/before && node --test --test-reporter=tap test/drawn/as-drawn.test.ts test/elements.test.ts test/unpacked.test.ts) > "$out/before.txt" 2>&1
grep -E '^ *(not )?ok ' "$out/before.txt"
while read -r name; do
  if grep -E '^ *not ok ' "$out/before.txt" | grep -qF -- "- $name"; then echo "main fails at: $name"; else echo "NOT RIGHT: main has no fault for: $name"; failed=1; fi
done <<'NAMES'
a part keeps the space that it gives itself where the page takes that from every element
what a page says of elements beside each other, and right inside of another, means those of its parts as well
what a part says of the page around it holds
an element of a release draws what its part draws
what a framework puts into an element, changes there and takes away again shows as if it had been written so
page.html and sheet.html open from a disk as the design was drawn
NAMES
echo "-- why"
grep -vE "^ *(at |stack:|duration_ms:|location:|type:|failureType:|code:|name:|operator:|\.\.\.|---|# )" "$out/before.txt" | cut -c1-260 | head -150

echo "== 2. four releases from the command line, unpacked where a site is built"
node cli.ts carry run/design/page.html slow-bread@1.0.0 --foundation run/design/foundation.txt --parts run/design/parts --assets run/design/pictures \
  --frames '390,390 dark,1440' --fonts /tmp/fonts --out "$out/carried" || failed=1
node cli.ts carry run/hard/page.html hard@1.0.0 --parts run/hard/parts --frames '390,1440' --fonts /tmp/fonts --out "$out/carried" || failed=1
node cli.ts carry run/given/page.html given@1.0.0 --parts run/given/parts --assets run/given/pictures --frames '390' --fonts /tmp/fonts --out "$out/carried" || failed=1
node cli.ts carry run/reset/page.html reset@1.0.0 --parts run/reset/parts --assets run/reset/pictures --frames '390,1440' --fonts /tmp/fonts --out "$out/carried" || failed=1
for name in slow-bread hard given reset; do
  tar -xf "$out/carried/$name-1.0.0/$name-1.0.0.tar" -C "$site" && (cd "$site/$name" && node verify.mjs) || failed=1
done

echo "== 3. their pages, opened from the disk"
for name in slow-bread hard given reset; do node run/open.ts "$site/$name" "$out/opened/$name" || failed=1; done

echo "== 4. what DESIGN.md says to write: a site of React, and a part in a page of another site"
(cd "$site" && npm init -y > /dev/null && npm install --no-audit --no-fund react@19 react-dom@19 @types/react@19 @types/react-dom@19 && node -p '`react ${require("react/package.json").version}`')
for name in slow-bread hard given reset; do node run/site.ts "$site" "$name" "$out/site/$name" || failed=1; done

echo "== 5. React changes what stands in the elements"
node run/stays.ts "$site" || failed=1

echo "== the same with the engine of main: what was wrong there in React. Nothing of this counts."
old=/tmp/old-site; rm -rf "$old" && mkdir "$old" && cp -R "$site/node_modules" "$site/package.json" "$old/"
(
  cd /tmp/before && node cli.ts carry run/reset/page.html reset@1.0.0 --parts run/reset/parts --assets run/reset/pictures --frames '390,1440' --fonts /tmp/fonts --out /tmp/old-carried > /dev/null \
    && tar -xf /tmp/old-carried/reset-1.0.0/reset-1.0.0.tar -C "$old" && timeout 120 node run/site.ts "$old" reset "$out/main"; timeout 120 node run/stays.ts "$old"
) 2>&1 | cut -c1-600 | head -60 | sed 's/^/main: /; s/NOT RIGHT/otherwise/'

echo "== 6. all that is written for React, with its types"
echo "declare module '*.css'" > "$site/site.d.ts"
echo '{"compilerOptions":{"target":"es2022","module":"esnext","moduleResolution":"bundler","jsx":"react-jsx","strict":true,"noEmit":true,"skipLibCheck":true,"types":[],"lib":["es2022","dom","dom.iterable"]},"include":["*/components/*.tsx","*.tsx","site.d.ts"]}' > "$site/tsconfig.json"
node node_modules/typescript/bin/tsc -p "$site" && echo "tsc --strict has nothing to say" || failed=1

exit $failed
