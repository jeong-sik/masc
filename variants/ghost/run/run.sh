#!/bin/bash
# The PDFs of the print layer in five versions of Ghostscript: 9.55 (Ubuntu 22.04), 10.00 (Debian 12), 10.02 (Ubuntu 24.04)
# and that of Debian 13, each in its own box, and on a Mac the newest. `made` is as the browser wrote it, and PDFium's picture
# of that is what the others are held against. `now` is finished by the layer, and its programs say `le {false} {true} ifelse`
# in the place of `gt`. The run before this one has the numbers of the other ways, for the same files. Only numbers are kept.
set -u
work=/tmp/ghost; mkdir -p "$work"; cp -R run/made run/now run/draw.sh "$work/"
python3 -m venv /tmp/py 2> /dev/null || { sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq python3-venv > /dev/null 2>&1; python3 -m venv /tmp/py; }
/tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/python run/versions.py "$work" /tmp/pdfium 2>&1
if [ "$(uname)" = Darwin ]; then
  brew install --quiet ghostscript > /tmp/brew.log 2>&1 || tail -5 /tmp/brew.log
  sh "$work/draw.sh" "$work" "$work/newest"; /tmp/py/bin/python run/versions.py "$work" "$work/newest" 2>&1
else
  sudo apt-get install -y -qq mupdf-tools > /tmp/mupdf.txt 2>&1 || tail -3 /tmp/mupdf.txt
  mkdir -p "$work/mupdf"; mutool -v 2>&1 | head -1 > "$work/mupdf/version"
  for fine in 100 200 300; do for way in now; do for file in "$work/$way"/*.pdf; do mutool draw -q -r $fine -c rgb -o "$work/mupdf/$way.$(basename "$file" .pdf).$fine.png" "$file" 2>> "$work/mupdf/said"; done; done; done
  [ -s "$work/mupdf/said" ] || rm -f "$work/mupdf/said"
  /tmp/py/bin/python run/versions.py "$work" "$work/mupdf" 2>&1
  for system in ubuntu:22.04 debian:12 ubuntu:24.04 debian:13; do
    docker run --rm -v "$work:/w" "$system" sh -c "apt-get update -qq > /dev/null 2>&1; apt-get install -y -qq ghostscript > /w/apt.${system//:/-}.txt 2>&1; sh /w/draw.sh /w /w/out.${system//:/-}" > "/tmp/box.${system//:/-}.txt" 2>&1 &
  done; wait
  for system in ubuntu-22.04 debian-12 ubuntu-24.04 debian-13; do
    [ -f "$work/out.$system/version" ] || { echo "== $system did not draw"; tail -5 "/tmp/box.$system.txt" "$work/apt.$system.txt"; continue; }
    echo "$system"; /tmp/py/bin/python run/versions.py "$work" "$work/out.$system" 2>&1
  done
fi
echo "== it ended with $?"
