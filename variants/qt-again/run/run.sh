#!/bin/bash
# The screen that somebody wrote for Qt Quick from the files for other apps alone, drawn, pressed, and held beside the picture of the page.
set -uo pipefail
out="$1"; mkdir -p "$out"
timeout 240 node --test run/release.ts > "$out/released.txt" 2>&1; echo "released: $?"
( sudo apt-get update -qq; sudo apt-get install -y -qq --no-install-recommends libegl1 libgl1 libopengl0 libxkbcommon0 libdbus-1-3 fontconfig ) > "$out/apt.txt" 2>&1; echo "libraries: $?"
python3 -m venv /tmp/venv && /tmp/venv/bin/pip install -q PySide6 pillow > "$out/pip.txt" 2>&1; echo "PySide6: $? $(/tmp/venv/bin/pip list 2>/dev/null | grep -i '^pyside6 ')"
mkdir -p /tmp/app; cp -R run/app /tmp/app/; cp -R /tmp/released/order-desk /tmp/app/order-desk
timeout 300 /tmp/venv/bin/python run/draw.py /tmp/app/app /tmp/released/order-desk/screen.json "$out" > "$out/drawn.txt" 2>&1; echo "drawn: $?"; head -80 "$out/drawn.txt"
cp /tmp/released/order-desk.390.webp "$out/"; ls -la "$out"
