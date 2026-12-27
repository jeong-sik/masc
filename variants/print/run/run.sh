#!/bin/bash
# Prints designs with the engine's own hand, draws the PDFs back with programs that did not make them, and holds them against the pictures.
set -u
out="$1"
limited() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "$!"' "$s" "$@"; }
# A question that takes two minutes, instead of all the rest.
if [ -f run/why-only ]; then limited 600 node run/why.ts "$out" 2>&1; echo "== it ended with $?"; exit 0; fi
# Whether the picture of a phone is drawn with the finger that its page was measured with: a layer of another session, on which this one stands.
if grep -q setTouchEmulationEnabled src/eyes/look.ts; then limited 120 node run/phone.ts 2>&1; echo "== the phones ended with $?"; fi
if [ "$(uname)" = Darwin ]; then brew install --quiet poppler > /tmp/brew.log 2>&1 || tail -5 /tmp/brew.log; swiftc -O run/render.swift -o /tmp/cgpdf || echo "no Quartz"
else sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq poppler-utils python3-venv ghostscript mupdf-tools qpdf > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log; fi
pdftoppm -v 2>&1 | head -1; for tool in gs qpdf; do command -v $tool > /dev/null && $tool --version | head -1; done; command -v mutool > /dev/null && mutool -v 2>&1 | head -1
python3 -m venv /tmp/py && /tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/pip list 2>/dev/null | grep -i -E "pdfium|pillow|numpy"
npm install --prefix /tmp/js --silent --no-fund --no-audit pdfjs-dist@6.5.438 @napi-rs/canvas@1 2>&1 | tail -3; ls /tmp/js/node_modules
limited 500 node run/asked.ts 2>&1; echo "== the asking ended with $?"
limited 1000 node run/made.ts "$out" 2>&1; echo "== the printing ended with $?"
limited 1400 /tmp/py/bin/python run/hold.py "$out" 2>&1; echo "== the holding ended with $?"
echo; echo "== a release from the command line, for a printer"
sed 's/<title><\/title>//' run/designs/h13-knife/page.html > /tmp/poster.html
limited 200 node cli.ts carry /tmp/poster.html slow-bread@1.0.0 --frames 1080x1350 --print A3 --bleed 3mm --out "$out/release" 2>&1 | tail -30; echo "== it ended with ${PIPESTATUS[0]}"
sed -n '/^## Files/,$p' "$out/release/slow-bread-1.0.0/slow-bread/DESIGN.md"
node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).print)' "$out/release/slow-bread-1.0.0/slow-bread/release.json"
echo "== what it says to a size that it does not know, and to a page that goes on below its screen"
limited 60 node cli.ts carry /tmp/poster.html slow-bread@1.0.1 --frames 1080x1350 --print B2 --out "$out/release"; limited 60 node cli.ts carry /tmp/poster.html slow-bread@1.0.1 --frames 390 --print A3 --out "$out/release"
find "$out/release" -type f | xargs ls -l 2>/dev/null | awk '{print $5, $NF}'
rm -rf "$out/release"
echo "== how many bytes a release has, for a plain sheet, for one of parts, and for one with a grain all over it (a Keeper is given files of up to 33554432)"
n=0
for design in plain-poster-fable laundry-1 tasteful-poster-fable; do
  at="run/designs/$design"; frame=$(cut -d, -f1 "$at/frames.txt" | tr -d ' \n'); more=()
  [ -f "$at/foundation.txt" ] && more+=(--foundation "$at/foundation.txt"); [ -d "$at/parts" ] && more+=(--parts "$at/parts")
  for size in A3 A1 4320x5400; do
    n=$((n + 1)); limited 200 node cli.ts carry "$at/page.html" "sheet@1.0.$n" --frames "$frame" --print "$size" ${more[@]+"${more[@]}"} --out "$out/sizes" > /tmp/sizes.txt 2>&1 || tail -3 /tmp/sizes.txt
    made="$out/sizes/sheet-1.0.$n"; of() { wc -c "$@" 2>/dev/null | awk '$2 != "total" { print $1 }' | sort -n | tail -1; }
    echo "$design for $size: tar $(of "$made"/*.tar), its largest PNG $(of "$made"/sheet/images/*.png), its PDF $(of "$made"/sheet/print/*.pdf), its fonts $(cat "$made"/sheet/fonts/*.woff2 2>/dev/null | wc -c | tr -d ' ')"
    rm -rf "$out/sizes"
  done
done
# What a comparison that did not end has left.
find "$out" \( -name large.png -o -name at2.png -o -name before.pdf ! -path '*/h24-fades/*' ! -path '*/h26-half/*' \) -delete
du -sh "$out"
