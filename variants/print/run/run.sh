#!/bin/bash
# Prints designs with the engine's own hand, draws the PDFs back with programs that did not make them, and holds them against the pictures.
set -u
out="$1"
limited() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "$!"' "$s" "$@"; }
# A question that takes two minutes, instead of all the rest.
if [ -f run/why-only ]; then limited 600 node run/why.ts "$out" 2>&1; echo "== it ended with $?"; exit 0; fi
if [ "$(uname)" = Darwin ]; then brew install --quiet poppler > /tmp/brew.log 2>&1 || tail -5 /tmp/brew.log; swiftc -O run/render.swift -o /tmp/cgpdf || echo "no Quartz"
else sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq poppler-utils python3-venv > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log; fi
pdftoppm -v 2>&1 | head -1
python3 -m venv /tmp/py && /tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/pip list 2>/dev/null | grep -i -E "pdfium|pillow|numpy"
npm install --prefix /tmp/js --silent --no-fund --no-audit pdfjs-dist@6.5.438 @napi-rs/canvas@1 2>&1 | tail -3; ls /tmp/js/node_modules
# The rest of the engine has not changed, and its tests take ten minutes on a Mac.
if [ "$(uname)" = Darwin ]; then tests=(test/print.test.ts test/pdf.test.ts test/release.test.ts test/drawn/print.test.ts test/lift-design-md.test.ts); else tests=('test/**/*.test.ts'); fi
limited 900 node --test --test-timeout=600000 "${tests[@]}" 2>&1; echo "== the tests ended with $?"
limited 1000 node run/made.ts "$out" 2>&1; echo "== the printing ended with $?"
limited 700 /tmp/py/bin/python run/hold.py "$out" 2>&1; echo "== the holding ended with $?"
echo; echo "== a release from the command line, for a printer"
sed 's/<title><\/title>//' run/designs/h13-knife/page.html > /tmp/poster.html
limited 200 node cli.ts carry /tmp/poster.html slow-bread@1.0.0 --frames 1080x1350 --print A3 --bleed 3mm --out "$out/release" 2>&1 | tail -30; echo "== it ended with ${PIPESTATUS[0]}"
sed -n '/^## Files/,$p' "$out/release/slow-bread/DESIGN.md" 2>/dev/null
node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).print)' "$out/release/slow-bread/release.json"
echo "== what it says to a size that it does not know, and to a page that goes on below its screen"
limited 60 node cli.ts carry /tmp/poster.html slow-bread@1.0.0 --frames 1080x1350 --print B2 --out "$out/release"; limited 60 node cli.ts carry /tmp/poster.html slow-bread@1.0.0 --frames 390 --print A3 --out "$out/release"
find "$out/release" -type f | xargs ls -l 2>/dev/null | awk '{print $5, $NF}'
rm -rf "$out/release"
# What a comparison that did not end has left.
find "$out" \( -name large.png -o -name at2.png -o -name before.pdf \) -delete
du -sh "$out"
