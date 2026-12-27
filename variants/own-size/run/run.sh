#!/bin/bash
# Holds what an import makes of a product against the product itself: four screens of masc's own dashboard, and 21 pages that load
# their fonts from Google Fonts, each by the engine as it was and by the one on trial. The first argument is where results go.
# It ends with 1 when a part failed or ran out of time, and when something that it needs did not come.
set -u
out="$1"; failed=""; got="$(mktemp -d)"; engine="$PWD"; here="$PWD/run"
# The job is ended after 45 minutes. The tests before this take about 3.
END=2340

# part NAME SECONDS COMMAND: what it says goes to NAME.txt too.
part() {
  local name="$1" most="$2" began=$SECONDS left=$((END - SECONDS)); shift 2
  if [ "$left" -le 0 ]; then echo "no time is left for $name"; failed="$failed $name"; return 1; fi
  perl -e 'alarm shift; exec @ARGV or die "$!"' $((most < left ? most : left)) "$@" 2>&1 | tee "$out/$name.txt"
  local ended="${PIPESTATUS[0]}"
  echo "$name took $((SECONDS - began)) s"
  [ "$ended" = 0 ] || { failed="$failed $name"; return 1; }
}
missing() { echo "$1 did not come"; failed="$failed $1"; }

# The pages are in Korean, and this system has no font for it.
{ sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; missing fonts-noto-cjk; }
packages="$got/packages"; mkdir -p "$packages/playwright-core"
# A package that is only taken out of its file runs nothing.
(cd "$packages" && npm pack --silent --ignore-scripts playwright-core@1.61.1 > /dev/null && tar -xzf ./*.tgz -C playwright-core --strip-components=1) || missing playwright-core
chrome="$(node --input-type=module -e 'import { findBrowser } from "./src/find-browser.ts"; console.log(await findBrowser(undefined))')"
"$chrome" --version

base="$got/base"
was() {
  git init -q "$base" && cd "$base" && git remote add origin https://github.com/jeong-sik/masc && git sparse-checkout set --no-cone /tools/design/ \
    && git fetch -q --depth 1 --filter=blob:none origin 906f453b89b9a4d6f763a0a4c296ade2850c7d41 && git -c advice.detachedHead=false checkout -q FETCH_HEAD \
    && cp -R "$here" tools/design/run && ln -s "$engine/node_modules" tools/design/node_modules
}
(was) || missing "the engine as it was"

echo "== four screens of masc's dashboard, saved without their fonts and read, against the live ones"
cp -R run/live "$out/live"
part hold 600 node run/hold.ts "$out" live --only-tell

echo "== the same screens with the fonts that people see there"
masc="$got/masc"
bring() {
  git init -q "$masc" && cd "$masc" && git remote add origin https://github.com/jeong-sik/masc \
    && git fetch -q --depth 1 origin d4b952d4f8492d37e7169f2be3b15b9f660522f2 && git -c advice.detachedHead=false checkout -q FETCH_HEAD \
    && cd dashboard && pnpm install --frozen-lockfile > /tmp/dashboard.log 2>&1 && pnpm build >> /tmp/dashboard.log 2>&1
}
if (bring); then
  cp run/screen.mjs "$masc/dashboard/e2e/take-screen.mjs"
  part dashboard 600 env -C "$masc/dashboard" pnpm exec tsx e2e/take-screen.mjs "$out" "$here/take-page.js" "$chrome" "$here/take.mjs"
else tail -20 /tmp/dashboard.log; missing dashboard; fi

echo "== pages that load their fonts from Google Fonts"
part original 600 node run/original.mjs "$out" "$chrome" "$packages"

echo "== all of them read and drawn with fonts that come by their names, by the engine as it was"
part before 900 env -C "$base/tools/design" node run/drawn.ts "$out" before
echo "== and by the one on trial"
part after 900 node run/drawn.ts "$out" after
echo "== how far each is from its original"
part far 900 node run/far.mjs "$out" "$chrome" "$packages"

echo "== a design whose foundation has no own( ) is drawn as before"
page=tasteful-essay-sonnet; plain="$out/plain"
part plain-lift 200 env -C "$base/tools/design" node cli.ts lift "run/pages/$page.html" plain --lang ko --out "$plain"
part plain-before 200 env -C "$base/tools/design" node cli.ts draw "$plain/plain.html" --foundation "$plain/plain.txt" --lang ko --frames 390,1440 --fonts /tmp/fonts --out "$plain/before"
part plain-after 200 node cli.ts draw "$plain/plain.html" --foundation "$plain/plain.txt" --lang ko --frames 390,1440 --fonts /tmp/fonts --out "$plain/after"
for file in plain.page.html plain.390.webp plain.1440.webp; do cmp "$plain/before/$file" "$plain/after/$file" && echo "$file is the same" || failed="$failed $file"; done

echo "== a release of such a page, and what is in it read once more"
cli="$out/cli"
part cli-lift 200 node cli.ts lift "run/pages/$page.html" shop --lang ko --out "$cli"
part cli-carry 300 node cli.ts carry "$cli/shop.html" shop@1.0.0 --foundation "$cli/shop.txt" --lang ko --frames 390,1440 --fonts /tmp/fonts --out "$cli/carried"
release="$cli/carried/shop-1.0.0/shop"
faces() { sed -nE 's/^ +[^ ]+ += ((own\()?".*)$/\1/p' "$1" | sort -u; }
echo "-- its font lists"; faces "$cli/shop.txt"
echo "-- what its DESIGN.md says of them"; grep -E 'levels|own measures|own\(' "$release/DESIGN.md" || failed="$failed nothing-was-told"
if grep -q size-adjust "$release/fonts.css"; then echo "one of its fonts is levelled"; failed="$failed fonts.css"; fi
for file in DESIGN.md tokens.json foundation.css page.html; do
  part "again-$file" 200 node cli.ts lift "$release/$file" shop --lang ko --out "$cli/again/$file"
  if [ -n "$(faces "$cli/shop.txt")" ] && [ "$(faces "$cli/again/$file/shop.txt")" = "$(faces "$cli/shop.txt")" ]; then echo "-- $file has the font lists as they were"
  else echo "-- $file has others"; faces "$cli/again/$file/shop.txt"; failed="$failed again-$file"; fi
done

# What the pictures in side/ and close/ show is not needed twice.
rm -f "$out"/original/*.png "$out"/dashboard-fonts/*.png
if [ -n "$failed" ]; then echo "== FAILED:$failed"; exit 1; fi
echo "== every part passed"
