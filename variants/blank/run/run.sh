#!/bin/bash
# Which of our flags has an empty page never come to be drawn, whether it does so too when nobody hurries, and whether
# another way of taking pictures helps. One way after the other, since it is the most frequent on an idle machine.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
rm -rf src-any; cp -R src src-any
python3 - <<'PY' || exit 1
import pathlib
p = pathlib.Path('src-any/eyes/browser.ts'); t = p.read_text()
for old, new in (('const FLAGS = [', 'export const OURS: readonly string[] = ['), ('spawn(program, [...FLAGS,', "spawn(program, [...((globalThis as { eyesFlags?: readonly string[] }).eyesFlags ?? OURS),")):
    assert t.count(old) == 1, f'{old} is written otherwise now'
    t = t.replace(old, new)
p.write_text(t)
PY
nproc 2>/dev/null || sysctl -n hw.ncpu
node run/blank.mjs list 0 "$out"
ask() { limited $(($2 + 90)) node run/blank.mjs "$1" "$2" "$out" "${3:-0}" 2>&1; }
ask bare 80; ask bare 80 300; ask free 80; free=$?; ask surface 80; ask both 50; ask plain 50; plain=$?; ask traced 100; ask bare 30
if [ "$free" = 3 ] && [ "$plain" = 0 ]; then
  echo "=== our flags, each time without one of them"
  for i in $(node run/blank.mjs list 0 "$out" | grep -v -e '--headless' -e '--remote-debugging-pipe' | cut -d' ' -f1); do ask "without:$i" 25; done
fi
rm -rf src-any
exit 0
