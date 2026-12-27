#!/bin/bash
# Whether three tests fail without what they are for. Runs in tools/design. The first argument is where results go.
set -u
out="$1"; failed=0
mkdir -p "$out"

# Runs one test as the engine is, and again with some of its words put back as they were.
without() {
  local file="$1" is="$2" was="$3" tests="$4" name="$5" kept=/tmp/kept.ts
  node --test --test-name-pattern="$name" "$tests" > "$out/with.txt" 2>&1; local passes=$?
  # A name that is in no test, and a test that is skipped, would pass as well.
  if [ $passes = 0 ] && grep -qE '^[^ ]+ pass 1$' "$out/with.txt"; then echo "passes: $name"; else echo "FAILS OR DID NOT RUN: $name"; tail -40 "$out/with.txt"; failed=1; fi
  cp "$file" "$kept"
  IS="$is" WAS="$was" node -e 'const fs = require("node:fs"), [, file] = process.argv, text = fs.readFileSync(file, "utf8"), { IS, WAS } = process.env; if (text.split(IS).length !== 2) throw new Error(`${file} does not have "${IS}" once`); fs.writeFileSync(file, text.replace(IS, () => WAS))' "$file" || failed=1
  if node --test --test-name-pattern="$name" "$tests" > "$out/without.txt" 2>&1; then echo "PASSES ALSO WITHOUT IT ($(uname))"; else echo "and fails without it: $(grep -m1 -A40 'AssertionError' "$out/without.txt" | tr '\n' ' ' | tr -s ' ' | cut -c1-900)"; fi
  cp "$kept" "$file"
}
if command -v fc-match > /dev/null; then
  echo "== what Fontconfig says of hinting, by itself and with the file that the engine gives its browser"
  home=/tmp/told; mkdir -p "$home/.config/fontconfig"
  node -e 'const fs = require("node:fs"), [, from, to] = process.argv; fs.writeFileSync(to, /<fontconfig>.*<\/fontconfig>/.exec(fs.readFileSync(from, "utf8"))[0])' src/eyes/browser.ts "$home/.config/fontconfig/fonts.conf"
  for who in "$HOME" "$home"; do echo "at home in $who: $(env -u XDG_CONFIG_HOME HOME="$who" fc-match -v sans-serif | grep -E 'hint|antialias|file:' | tr -s '\t\n ' ' ')"; done
fi
echo "== the tests, with what they are for and without it"
# macOS moves no letter to the rows of a screen, so the first passes there either way.
without src/eyes/browser.ts '<bool>false</bool>' '<bool>true</bool>' test/page.test.ts 'letters keep the shape that their font gives them'
without src/eyes/look.ts 'Math.max(1, Math.floor(px * scale)) / scale' 'px + 0 * scale' test/page.test.ts 'a page that ends within a point of a smaller picture'
without src/tree.ts 'trimmed(trimmed(part.childNodes, AT_START).toReversed(), AT_END).toReversed()' 'part.childNodes' test/elements.test.ts 'a word stands right beside a part'
exit $failed
