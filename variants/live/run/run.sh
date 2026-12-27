#!/bin/bash
# Takes pages that run in a browser with the script of the skill, and holds what the engine makes of the
# files against the live pages. The first argument is where results go. It ends with 1 when a part failed
# or ran out of time, and when something that it needs did not come.
set -u
out="$1"; failed=""; got="$(mktemp -d)"; here="$PWD/run"
# The job is ended after 45 minutes.
END=2400

# part NAME SECONDS COMMAND: what it says goes to NAME.txt too. macOS has no timeout.
part() {
  local name="$1" most="$2" began=$SECONDS left=$((END - SECONDS)); shift 2
  if [ "$left" -le 0 ]; then echo "no time is left for $name"; failed="$failed $name"; return 1; fi
  perl -e 'alarm shift; exec @ARGV or die "$!"' $((most < left ? most : left)) "$@" 2>&1 | tee "$out/$name.txt"
  local ended="${PIPESTATUS[0]}"
  echo "$name took $((SECONDS - began)) s"
  [ "$ended" = 0 ] || { failed="$failed $name"; return 1; }
}
missing() { echo "$1 did not come"; failed="$failed $1"; }

if [ "$(uname)" = Linux ]; then
  # The pages are in Korean, and this system has no font for it.
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || { tail -5 /tmp/apt.log; missing fonts-noto-cjk; }
fi
packages="$got/packages"
while read -r folder package; do
  mkdir -p "$packages/$folder"
  # A package that is only taken out of its file runs nothing.
  (cd "$packages" && npm pack --silent --ignore-scripts "$package" > /dev/null && tar -xzf ./*.tgz -C "$folder" --strip-components=1) || missing "$package"
  rm -f "$packages"/*.tgz
done <<'LIST'
playwright-core playwright-core@1.61.1
gaegu @fontsource/gaegu@5.2.6
LIST
chrome="$(node --input-type=module -e 'import { findBrowser } from "./src/find-browser.ts"; console.log(await findBrowser(undefined))')"
echo "$chrome"

echo "== a small app of our own, taken in three screens"
part app 600 node run/app.mjs "$out" run/take-page.js "$chrome" "$packages"
echo "== the same, as it was saved and as it was read, against the live pages"
part hold-app 900 node run/hold.ts "$out" app

echo "== the command line: one of them read and drawn, as an import does it"
cli="$out/cli"
part cli-lift 200 node cli.ts lift "$out/app/today-1440.html" slow-bread --lang ko --out "$cli"
part cli-draw 200 node cli.ts draw "$cli/slow-bread.html" --foundation "$cli/slow-bread.txt" --lang ko --frames 390,1440 --fonts /tmp/fonts --out "$cli/drawn"

echo "== masc's own dashboard, with the data of its tests"
masc="$got/masc"
bring() {
  git init -q "$masc" && cd "$masc" && git remote add origin https://github.com/jeong-sik/masc \
    && git fetch -q --depth 1 origin d4b952d4f8492d37e7169f2be3b15b9f660522f2 && git -c advice.detachedHead=false checkout -q FETCH_HEAD \
    && cd dashboard && pnpm install --frozen-lockfile > /tmp/dashboard.log 2>&1 && pnpm build >> /tmp/dashboard.log 2>&1
}
if (bring); then
  cp run/screen.mjs "$masc/dashboard/e2e/take-screen.mjs"
  # What becomes of it is told, and is no failure: nobody has seen yet how near such a page comes.
  part dashboard 900 env -C "$masc/dashboard" pnpm exec tsx e2e/take-screen.mjs "$out" "$here/take-page.js" "$chrome" "$here/take.mjs"
  for folder in dashboard dashboard-fonts; do part "hold-$folder" 900 node run/hold.ts "$out" "$folder" --only-tell; done
else tail -20 /tmp/dashboard.log; missing dashboard; fi

if [ -n "$failed" ]; then echo "== FAILED:$failed"; exit 1; fi
echo "== every part passed"
