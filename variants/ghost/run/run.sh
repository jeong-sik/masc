#!/bin/bash
# The PDFs of the print layer in five versions of Ghostscript: 9.55 (Ubuntu 22.04), 10.00 (Debian 12), 10.02 (Ubuntu 24.04)
# and that of Debian 13, each in its own box, and on a Mac the newest. `made` is as it was, `first` sets the state of a
# ground before its pattern, `now` gives the masks in groups greys of one number too. Only numbers are kept.
set -u
work=/tmp/ghost; mkdir -p "$work"; cp -R run/made run/first run/now run/draw.sh "$work/"
python3 -m venv /tmp/py 2> /dev/null || { sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq python3-venv > /dev/null 2>&1; python3 -m venv /tmp/py; }
/tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/python run/versions.py "$work" /tmp/pdfium 2>&1
if [ "$(uname)" = Darwin ]; then
  brew install --quiet ghostscript > /tmp/brew.log 2>&1 || tail -5 /tmp/brew.log
  sh "$work/draw.sh" "$work" "$work/newest"; /tmp/py/bin/python run/versions.py "$work" "$work/newest" 2>&1
else
  for system in ubuntu:22.04 debian:12 ubuntu:24.04 debian:13; do
    docker run --rm -v "$work:/w" "$system" sh -c "apt-get update -qq > /dev/null 2>&1; apt-get install -y -qq ghostscript > /w/apt.${system//:/-}.txt 2>&1; sh /w/draw.sh /w /w/out.${system//:/-}" > "/tmp/box.${system//:/-}.txt" 2>&1 &
  done; wait
  for system in ubuntu-22.04 debian-12 ubuntu-24.04 debian-13; do
    [ -f "$work/out.$system/version" ] || { echo "== $system did not draw"; tail -5 "/tmp/box.$system.txt" "$work/apt.$system.txt"; continue; }
    echo "$system"; /tmp/py/bin/python run/versions.py "$work" "$work/out.$system" 2>&1
  done
fi
echo "== it ended with $?"
