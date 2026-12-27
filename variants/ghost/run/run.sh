#!/bin/bash
# Why Ghostscript leaves out a ground that fades, and which other way to write it is drawn as it should be: the one of
# Ubuntu 24.04 (10.02.1), and on a Mac the newest. All that is needed is told in the log.
set -u
if [ "$(uname)" = Darwin ]; then brew install --quiet ghostscript > /tmp/brew.log 2>&1 || tail -5 /tmp/brew.log
else sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq ghostscript python3-venv > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log; fi
python3 -m venv /tmp/py && /tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/python run/vary.py run/made "$(command -v gs)" 2>&1; echo "== it ended with $?"
