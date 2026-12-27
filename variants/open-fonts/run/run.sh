#!/bin/bash
# Holds the free families that Google Fonts does not serve against their sources, draws with each of them, and takes a
# release with two of them. The first argument is where results go. It ends with 1 when a part failed or ran out of time.
set -u
out="$1"; failed=""

# part NAME SECONDS COMMAND: what it says goes to NAME.txt too. macOS has no timeout.
part() {
  local name="$1" most="$2" began=$SECONDS; shift 2
  perl -e 'alarm shift; exec @ARGV or die "$!"' "$most" "$@" 2>&1 | tee "$out/$name.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || failed="$failed $name"
  echo "$name took $((SECONDS - began)) s"
}

echo "== the table, made again from the sources"
cp data/open-fonts.json /tmp/committed.json
part table 600 node scripts/open-fonts-table.ts
if cmp data/open-fonts.json /tmp/committed.json; then echo "the table is what the sources say"; else cp data/open-fonts.json "$out/open-fonts.json"; failed="$failed the-table-is-another"; fi
cp /tmp/committed.json data/open-fonts.json

part drawn 900 node run/drawn.ts "$out"
echo "== pages that have a rule of their own for a font, and not the font"
part dead 600 node run/dead.ts "$out"
echo "== a page that names Pretendard before Noto Sans KR"
part instead 300 node run/instead.ts "$out"
echo "== a screen of masc's own dashboard, taken out of a running browser without its font files"
part real 300 node run/real.ts "$out"

echo "== a release from the command line, opened from the disk with its whole fonts"
part cli-carry 300 node cli.ts carry run/pages/tides.html paper-boats@1.0.0 --foundation run/pages/tides.txt --frames '390,1440' --fonts /tmp/fonts --out "$out/carried"
mkdir -p /tmp/site && tar -xf "$out/carried/paper-boats-1.0.0/paper-boats-1.0.0.tar" -C /tmp/site || failed="$failed tar"
(cd /tmp/site/paper-boats && node verify.mjs) || failed="$failed verify"
ls -l /tmp/site/paper-boats/fonts
for licence in /tmp/site/paper-boats/fonts/*.licence.txt; do echo "-- $(basename "$licence")"; grep -E '^Copyright (\(c\) )?[0-9]{4}|^SIL OPEN FONT LICENSE Version' "$licence"; done
part opened 300 node run/open.ts /tmp/site/paper-boats "$out/opened"

echo "== a file that is not the known one is not used, and that is told"
node -e 'const f = "data/open-fonts.json", { readFileSync, writeFileSync } = require("node:fs"); writeFileSync(f, readFileSync(f, "utf8").replace(/("sha256": ")3090/, "$10000"))'
part refused 200 node cli.ts draw run/pages/tides.html --foundation run/pages/tides.txt --frames 390 --fonts /tmp/other-fonts --out /tmp/refused
grep -q '"Pretendard" could not be fetched: raw.githubusercontent.com sent another file' "$out/refused.txt" || failed="$failed nothing-was-told"
cp /tmp/committed.json data/open-fonts.json

if [ -n "$failed" ]; then echo "== FAILED:$failed"; exit 1; fi
echo "== every part passed"
