#!/bin/bash
# Ways to write a PDF whose colours fade, drawn with Ghostscript: that of Ubuntu 24.04 (10.02.1), and on a Mac the
# newest. The numbers are told in the log, and two rows of small pictures are kept in the folder that is given.
set -u
if [ "$(uname)" = Darwin ]; then brew install --quiet ghostscript poppler > /tmp/brew.log 2>&1 || tail -5 /tmp/brew.log
else sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq ghostscript poppler-utils python3-venv > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log; fi
python3 -m venv /tmp/py && /tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/python run/beside.py run/made run/now "$(command -v gs)" 2>&1; echo "== the two ways ended with $?"
/tmp/py/bin/python run/ways.py run/made "$(command -v gs)" "$1" 2>&1; echo "== it ended with $?"
