#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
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
answers() {
  cases 2>&1 | tee "$out/cases-$1.txt"
  long 2>&1 | tee "$out/long-$1.txt"
  limited 900 node run/parts.mjs 1 150 2>&1 | tee "$out/parts-$1.txt" | head -60 | cut -c1-900
  limited 900 node run/parts.mjs 2 150 nested 2>&1 | tee "$out/nested-$1.txt" | head -60 | cut -c1-900
}
answers as-it-is
echo "######## the outline of a part around a part"
limited 120 node cli.ts draw run/cases/11-a-part-around-a-part/page.html --parts run/cases/11-a-part-around-a-part/parts --frames 390 --out "$out/11" --fonts /tmp/fonts 2>&1 | head -30
# Pages made of parts and laid out by a model, without a browser. Nothing but the edits happened, so the braces are to be empty.
modelled() {
  local seed=0
  for kind in "" nested around slots beside swaps wraps; do
    seed=$((seed + 1))
    echo "== ${kind:-plain}: what leads back to nobody, then what is said to be written by somebody else"
    limited 400 node run/loose.mjs "$seed" 1500 $kind 2>&1 | head -40 | cut -c1-400
    limited 400 node run/who.mjs "$((seed + 100))" 1000 $kind 2>&1 | head -40 | cut -c1-400
  done
}
echo "######## a poster that nobody changed, and other ways to start the browser"
poster() {
  for flag in "" --disable-gpu-rasterization --disable-gpu; do
    echo "== ${flag:-as it is started}"
    rm -rf src-started; cp -R src src-started
    [ -z "$flag" ] || sed -i.bak "s/'--disable-partial-raster',/'--disable-partial-raster', '$flag',/" src-started/eyes/browser.ts
    grep -c -- "'--disable-partial-raster', '--" src-started/eyes/browser.ts
    limited 200 node run/poster.mjs src-started 2>&1 | cut -c1-300
  done
  rm -rf src-started
}
poster 2>&1 | tee "$out/poster.txt"
echo "######## parts in parts, by a model"
modelled 2>&1 | tee "$out/modelled.txt"
node run/sums.mjs "$out/modelled.txt" | tee "$out/sums.txt"
echo "######## a release inside other sites"
limited 300 node run/release.mjs /tmp/sites 2>&1 | tee "$out/release.txt" | cut -c1-700
echo "######## components of React, held against the drawing"
limited 300 node run/react.mjs 2>&1 | tee "$out/react.txt" | cut -c1-900
