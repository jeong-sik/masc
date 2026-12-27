#!/bin/bash
# Whether a release is drawn as its drawings are, also with whole fonts and as a site of React, and whether the tests
# for that fail without what they are for. Runs in tools/design. The first argument is where results go.
set -u
out="$1"; failed=0; site=/tmp/site
mkdir -p "$out"; rm -rf "$site" && mkdir "$site"

# Runs one test as the engine is, and again with some of its words put back as they were.
without() {
  local file="$1" is="$2" was="$3" name="$4" kept=/tmp/kept.ts
  node --test --test-name-pattern="$name" test/page.test.ts > "$out/with.txt" 2>&1 && echo "passes: $name" || { echo "FAILS: $name"; tail -40 "$out/with.txt"; failed=1; }
  cp "$file" "$kept"
  IS="$is" WAS="$was" node -e 'const fs = require("node:fs"), [, file] = process.argv, text = fs.readFileSync(file, "utf8"), { IS, WAS } = process.env; if (text.split(IS).length !== 2) throw new Error(`${file} has no "${IS}"`); fs.writeFileSync(file, text.replace(IS, () => WAS))' "$file" || failed=1
  if node --test --test-name-pattern="$name" test/page.test.ts > "$out/without.txt" 2>&1; then echo "PASSES ALSO WITHOUT IT ($(uname)): $name"; else echo "and fails without it: $(grep -m1 -A12 'AssertionError' "$out/without.txt" | tr '\n' ' ' | cut -c1-600)"; fi
  cp "$kept" "$file"
}
echo "== the new tests"
without src/eyes/browser.ts '<bool>false</bool>' '<bool>true</bool>' 'letters keep the shape that their font gives them'
without src/eyes/look.ts 'Math.max(1, Math.floor(px * scale)) / scale' 'px + 0 * scale' 'a page that ends within a point of a smaller picture'

(cd "$site" && npm init -y > /dev/null && npm install --no-audit --no-fund react@19 react-dom@19 @types/react@19 @types/react-dom@19)
for name in hard plain-essay tasteful-essay; do
  if [ "$name" = hard ]; then file=run/hard/page.html; parts=(--parts run/hard/parts); else file="scripts/planted/$name.html"; parts=(); fi
  echo "== $name"
  node cli.ts carry "$file" "$name@1.0.0" ${parts[@]+"${parts[@]}"} --frames '390,1440' --fonts /tmp/fonts --out /tmp/right > "$out/$name.txt" 2>&1 || { echo "$name was not carried"; tail -20 "$out/$name.txt"; failed=1; continue; }
  tar -xf "/tmp/right/$name-1.0.0.tar" -C "$site"
  node run/open.ts "$site/$name" "$out/$name" || failed=1
  node run/site.ts "$site" "$name" "$out/$name" || failed=1
  node run/again.ts "$site" "$name" "$out/$name" || failed=1
done
exit $failed
