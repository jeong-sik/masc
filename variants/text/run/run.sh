#!/bin/bash
# What this run is asked for beside the tests. The first argument is where results go.
set -u
out="$1"
# macOS has no timeout.
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' 400 "$@"; }
for page in run/pages/{bakery,p1-table-of-parts,s04-hollow-letters}.html; do
  name="$(basename "$page" .html)"
  echo "== $name"
  asked=(--frames 390,1440)
  [ -f "run/pages/$name.txt" ] && asked+=(--foundation "run/pages/$name.txt")
  case "$name" in
    s*) asked+=(--foundation run/pages/bread.txt) ;;
    p*) asked+=(--foundation run/pages/bread.txt --parts run/parts) ;;
  esac
  mkdir -p "$out/$name"
  limited node cli.ts draw "$page" "${asked[@]}" --out "$out/$name" --fonts /tmp/fonts 2>&1 | tee "$out/$name/report.txt"
done

echo "== 29: one font: of 4 MB, with the usual memory"
node -e 'process.stdout.write("<style>p{font:"+"a ".repeat(150000)+"}</style><p>x</p>")' > /tmp/big.html
limited node cli.ts draw /tmp/big.html --frames 390 --out "$out/big" --fonts /tmp/fonts 2>&1 | cut -c1-400 | tail -8

echo "== 4 and 5: families from the real font service, into an empty folder"
printf '<style>p{font-family:"Crimson Text"}b{font-family:Dongle}</style><p>Plain <em>slanted</em> and <b>둥글게 굵게</b></p>' > /tmp/faces.html
rm -rf /tmp/fresh-fonts
limited node cli.ts draw /tmp/faces.html --frames 390 --out "$out/faces" --fonts /tmp/fresh-fonts 2>&1 | tail -12
find /tmp/fresh-fonts -type f | sed 's#/tmp/fresh-fonts/##' | sort | head -20

echo "== 35: a shadow with a spread below zero"
printf 'foundation shade\ncolour\n  ink = #222222\nshape\n  lift = shadow(0px, 4px, -8px, ink)\n' > /tmp/shade.txt
node cli.ts values /tmp/shade.txt; echo "ended with $?"

echo "== 52: a bundle into a folder that holds something else"
rm -rf /tmp/keep && mkdir /tmp/keep && touch /tmp/keep/mine.txt
node scripts/bundle.ts /tmp/keep; echo "ended with $?"; ls /tmp/keep
rm -rf /tmp/bundle && node scripts/bundle.ts /tmp/bundle; echo "ended with $?"; ls -la /tmp/bundle
