#!/bin/bash
# Whether a picture that is asked for never comes, as in run 52134596577, and whether that has to do with what #63966
# does around pictures: it sets the touch screen anew after each of a phone, and takes one more of a point on a desk
# without a mouse. "now" is the engine as it is, "before" the one without these two. Two of each run side by side, so
# that the machine is as busy as it is with the tests. The first argument is where results go. It ends with 1 when one
# of them did not come to its end.
set -u
out="$1"; failed=0; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
rm -rf src-now src-before; cp -R src src-now; cp -R src src-before
python3 - <<'PY' || exit 1
import pathlib, re
p = pathlib.Path('src-before/eyes/look.ts'); t = p.read_text()
again = "    if (active && isPhone(active)) await page.call('Emulation.setTouchEmulationEnabled', emulationOf(active).touch)\n"
assert t.count(again) == 1, 'the touch screen is set otherwise now'
t = t.replace(again, '')
t, n = re.subn(r"    if \(!isPhone\(frame\) && !\(await page\.run\(\(\) => matchMedia\('\(pointer: fine\)'\)\.matches\)\)\) \{\n(?:      .*\n)+?    \}\n", '', t)
assert n == 1, 'the point is taken otherwise now'
p.write_text(t)
PY
diff src-now/eyes/look.ts src-before/eyes/look.ts
nproc 2>/dev/null || sysctl -n hw.ncpu
all=()
for n in 1 2; do for way in now before; do limited 1500 node run/stuck.mjs "src-$way" 1200 > "$out/$way.$n.txt" 2>&1 & all+=("$!"); done; done
for one in "${all[@]}"; do wait "$one" || { echo "one ended with $?"; failed=1; }; done
for f in "$out"/now.[12].txt "$out"/before.[12].txt; do echo "=== $(basename "$f" .txt)"; cut -c1-1500 "$f"; done
echo "=== in short"
grep -h " pictures came" "$out"/*.txt
rm -rf src-now src-before
exit $failed
