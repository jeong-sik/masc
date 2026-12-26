#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
# Each case is answered twice: by the engine as it is, and with proposal.patch.
set -u
out="$1"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
cases() {
  for c in run/cases/*/; do
    c="${c%/}"; echo "== $(basename "$c")"
    asked=(--frames "$(cat "$c/frames")" --fonts /tmp/fonts)
    [ -f "$c/foundation.txt" ] && asked+=(--foundation "$c/foundation.txt")
    [ -f "$c/after.txt" ] && asked+=(--after "$c/after.txt")
    [ -d "$c/parts" ] && asked+=(--parts "$c/parts")
    if [ -f "$c/other.html" ]; then change="$c/other.html"; else change="$(cat "$c/edits.json")"; fi
    limited 120 node cli.ts differ "$c/page.html" "$change" "${asked[@]}" 2>&1 | cut -c1-600
  done
}
long() {
  for rows in 500 1000 2000 4000; do
    node -e 'const n = Number(process.argv[1]); process.stdout.write("<main><p>top</p><ul>" + Array.from({ length: n }, (_, i) => `<li>row ${i}</li>`).join("") + "</ul></main>")' "$rows" > /tmp/long.html
    echo "== $rows rows, and one more put first"
    limited 400 node run/long.mjs /tmp/long.html '[{"put":"<li>One more row</li>","where":"before","of":"e4"}]' 2>&1 | tail -3 | cut -c1-300
    echo "ended with $?"
  done
}
both() {
  cases 2>&1 | tee "$out/cases-$1.txt"
  long 2>&1 | tee "$out/long-$1.txt"
  limited 900 node run/parts.mjs 1 150 2>&1 | tee "$out/parts-$1.txt" | head -60 | cut -c1-900
  limited 900 node run/parts.mjs 2 150 nested 2>&1 | tee "$out/nested-$1.txt" | head -60 | cut -c1-900
}
echo "######## as it is"
both as-it-is
echo "######## the outline of a part around a part"
limited 120 node cli.ts draw run/cases/11-a-part-around-a-part/page.html --parts run/cases/11-a-part-around-a-part/parts --frames 390 --out "$out/11" --fonts /tmp/fonts 2>&1 | head -30
echo "######## a release inside other sites"
limited 300 node run/release.mjs /tmp/sites 2>&1 | tee "$out/release.txt" | cut -c1-700
echo "######## the same with the proposal for the release"
if patch -p3 < run/release-proposal.patch; then
  node node_modules/typescript/bin/tsc -p . ; echo "types ended with $?"
  node --test test/carry.test.ts test/components.test.ts test/elements.test.ts test/styles.test.ts test/release.test.ts test/unpacked.test.ts 2>&1 | tail -60 | cut -c1-300
  limited 300 node run/release.mjs /tmp/sites-proposed 2>&1 | tee "$out/release-proposed.txt" | cut -c1-700
fi
echo "######## with the proposal"
patch -p3 < run/proposal.patch || exit 0
node node_modules/typescript/bin/tsc -p . ; echo "types ended with $?"
node --test 'test/differ*.test.ts' 'test/nodes*.test.ts' 2>&1 | tail -60 | cut -c1-300
both proposed
