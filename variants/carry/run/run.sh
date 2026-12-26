#!/bin/bash
# What a release has to show beside the tests: with fonts from the network, and
# with the types of React. Runs in tools/design. The first argument is where
# results go. It ends with 1 when one of the four did not come out.
set -u
out="$1"; failed=0

echo "== 1. a release from the command line"
node cli.ts carry run/design/page.html slow-bread@1.0.0 --foundation run/design/foundation.txt --parts run/design/parts --assets run/design/pictures \
  --frames '390,390 dark,1440' --fonts /tmp/fonts --out "$out/carried" || failed=1

echo "== 2. its tar, unpacked"
rm -rf /tmp/unpacked && mkdir /tmp/unpacked && tar -xf "$out/carried/slow-bread-1.0.0.tar" -C /tmp/unpacked \
  && diff -r "$out/carried/slow-bread" /tmp/unpacked/slow-bread && echo "the tar holds the folder" || failed=1

echo "== 3. its pages, opened from the disk"
node run/open.ts /tmp/unpacked/slow-bread "$out/opened" || failed=1

echo "== 4. its components, with the types of React"
rm -rf /tmp/react && mkdir /tmp/react && cp -R /tmp/unpacked/slow-bread/components /tmp/react/
echo '{"compilerOptions":{"target":"es2022","module":"esnext","moduleResolution":"bundler","jsx":"react-jsx","strict":true,"noEmit":true,"skipLibCheck":true,"types":[],"lib":["es2022","dom"]},"include":["components/*.tsx"]}' > /tmp/react/tsconfig.json
(cd /tmp/react && npm init -y > /dev/null && npm install --no-audit --no-fund react@19 @types/react@19) \
  && node node_modules/typescript/bin/tsc -p /tmp/react && echo "tsc --strict has nothing to say" || failed=1

echo "== 5. its files, which are the same on every machine but for the drawings and the list of them"
(cd /tmp/unpacked/slow-bread && find . -type f ! -path './drawings/*' ! -name release.json | LC_ALL=C sort | xargs shasum -a 256) | tee "$out/files.txt"

exit $failed
