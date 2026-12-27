#!/bin/bash
# Two ways of writing a PDF that Ghostscript needs: whether its pictures come nearer to those of the other readers, and
# whether nothing changes in those. Ubuntu 24.04 has 10.02.1. All that is needed is told in the log.
set -u
sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq ghostscript poppler-utils python3-venv > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
python3 -m venv /tmp/py && /tmp/py/bin/pip install --quiet pypdfium2 pillow numpy 2>&1 | tail -2
/tmp/py/bin/python run/beside.py run/made run/now "$(command -v gs)" 2>&1; echo "== it ended with $?"
