#!/bin/bash
# Prints designs in several ways, measures each, and draws the PDFs back with programs that did not make them.
set -u
out="$1"
limited() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "$!"' "$s" "$@"; }
if [ "$(uname)" = Darwin ]; then brew install --quiet poppler > /tmp/brew.log 2>&1 || tail -5 /tmp/brew.log; swiftc -O run/render.swift -o /tmp/cgpdf || echo "no Quartz"
else sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq poppler-utils python3-venv > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log; fi
pdftoppm -v 2>&1 | head -1
python3 -m venv /tmp/py && /tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/pip list 2>/dev/null | grep -i -E "pdfium|pillow|numpy"
limited 1500 node run/probe.ts "$out" 2>&1; echo "== the probe ended with $?"
limited 900 /tmp/py/bin/python run/hold.py "$out" 2>&1; echo "== the holding ended with $?"
du -sh "$out"
