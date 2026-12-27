#!/bin/bash
# What a release has to show beside the tests: with fonts from the network, and
# with React itself. Runs in tools/design. The first argument is where results
# go. It ends with 1 when something did not come out.
set -u
out="$1"; failed=0; site=/tmp/site
mkdir -p "$out"; rm -rf "$site" && mkdir "$site"

echo "== 1. three releases from the command line"
node cli.ts carry run/design/page.html slow-bread@1.0.0 --foundation run/design/foundation.txt --parts run/design/parts --assets run/design/pictures \
  --frames '390,390 dark,1440' --fonts /tmp/fonts --out "$out/carried" || failed=1
node cli.ts carry run/hard/page.html hard@1.0.0 --parts run/hard/parts --frames '390,1440' --fonts /tmp/fonts --out "$out/carried" || failed=1

node cli.ts carry run/given/page.html given@1.0.0 --parts run/given/parts --assets run/given/pictures --frames '390' --fonts /tmp/fonts --out "$out/carried" || failed=1

echo "== 1b. the next version stands beside the first, and the same one a second time is refused"
of() { (cd "$out/carried" && find "$1" -type f | LC_ALL=C sort | xargs shasum -a 256); }
was="$(of hard-1.0.0)"
node cli.ts carry run/hard/page.html hard@1.0.1 --frames 390 --fonts /tmp/fonts --out "$out/carried" > /dev/null || failed=1
if node cli.ts carry run/hard/page.html hard@1.0.0 --frames 390 --fonts /tmp/fonts --out "$out/carried"; then echo "NOT RIGHT: it was written over the first"; failed=1; fi
[ "$was" = "$(of hard-1.0.0)" ] && echo "the first one is as it was" || { echo "NOT RIGHT: the first one has changed"; failed=1; }
ls -A "$out/carried" "$out/carried/hard-1.0.1"

echo "== 2. their tars, unpacked where a site is built"
for name in slow-bread hard given; do
  tar -xf "$out/carried/$name-1.0.0/$name-1.0.0.tar" -C "$site" && diff -r "$out/carried/$name-1.0.0/$name" "$site/$name" && echo "the tar holds the folder of $name" || failed=1
done

echo "== 3. their pages, opened from the disk"
for name in slow-bread hard given; do node run/open.ts "$site/$name" "$out/opened/$name" || failed=1; done

echo "== 4. what DESIGN.md says to write, written and opened: a part in a page of another site, and a site of React"
(cd "$site" && npm init -y > /dev/null && npm install --no-audit --no-fund react@19 react-dom@19 @types/react@19 @types/react-dom@19)
for name in slow-bread hard given; do node run/site.ts "$site" "$name" "$out/site/$name" || failed=1; done

echo "== 5. eleven pages that others drew, as sites of React"
for file in scripts/planted/*.html; do
  name="$(basename "$file" .html)"; mkdir -p "$out/right"
  node cli.ts carry "$file" "$name@1.0.0" --frames '390,1440' --fonts /tmp/fonts --out /tmp/right > "$out/right/$name.txt" 2>&1 || { echo "$name was not carried"; tail -20 "$out/right/$name.txt"; failed=1; continue; }
  tar -xf "/tmp/right/$name-1.0.0/$name-1.0.0.tar" -C "$site"
  node run/open.ts "$site/$name" "$out/right/$name" || failed=1
  node run/site.ts "$site" "$name" "$out/right/$name" || failed=1
done

echo "== 6. all that is written for React, with its types"
echo "declare module '*.css'" > "$site/site.d.ts"
echo '{"compilerOptions":{"target":"es2022","module":"esnext","moduleResolution":"bundler","jsx":"react-jsx","strict":true,"noEmit":true,"skipLibCheck":true,"types":[],"lib":["es2022","dom","dom.iterable"]},"include":["*/components/*.tsx","*.tsx","site.d.ts"]}' > "$site/tsconfig.json"
node node_modules/typescript/bin/tsc -p "$site" && echo "tsc --strict has nothing to say" || failed=1

echo "== 7. the files, which are the same on every machine but for the drawings and the list of them"
for name in slow-bread hard given; do (cd "$out/carried/$name-1.0.0/$name" && find . -type f ! -path './drawings/*' ! -name release.json | LC_ALL=C sort | xargs shasum -a 256) | tee "$out/files-$name.txt"; done

exit $failed
