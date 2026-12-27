#!/bin/bash
# Whether the engine still needs --run-all-compositor-stages-before-draw. With it Chromium waits without end for a page that
# owes a frame, so now and then a picture never comes (see firstshot). It was put in on December 26 because a box that rolls
# sideways is a layer of its own: on a page of 40 of them a picture lacked words of one on 20 runs of 20. A day later the
# engine began to switch CCSlimming off, which takes for painted what lies out of sight, and that may have been the reason.
#   as    the engine as it is
#   free  without the flag
#   then  as it was before the flag: without it, with CCSlimming, and with whatever paints by a graphics card.
#         Words have to be missing here, or this check finds nothing and says nothing.
# All ways run side by side, so that each has the same busy machine. The first argument is where results go. It ends with 1
# when one of them did not come to its end.
set -u
out="$1"; failed=0; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
rm -rf src-free src-then; cp -R src src-free; cp -R src src-then
python3 - <<'PY' || exit 1
import pathlib
def change(way, old, new):
    p = pathlib.Path(f'src-{way}/eyes/browser.ts'); t = p.read_text()
    assert t.count(old) == 1, f'the flags are written otherwise now: {old}'
    p.write_text(t.replace(old, new))
for way in ('free', 'then'): change(way, "  '--run-all-compositor-stages-before-draw',\n", "")
change('then', 'IsolateSandboxedIframes,CCSlimming', 'IsolateSandboxedIframes')
change('then', "'--disable-partial-raster', '--disable-gpu-rasterization',", "'--disable-partial-raster',")
PY
diff -r src src-free; diff -r src src-then
nproc 2>/dev/null || sysctl -n hw.ncpu
all=()
for one in as.1 as.2 free.1 free.2 then.1; do limited 1500 node run/rolling.mjs "$one" 1200 "$out" > "$out/$one.txt" 2>&1 & all+=("$!"); done
for one in "${all[@]}"; do wait "$one" || { echo "one ended with $?"; failed=1; }; done
for f in "$out"/*.txt; do echo "=== $(basename "$f" .txt)"; cut -c1-600 "$f" | head -60; done
echo "=== in short"
grep -h "^in short" "$out"/*.txt
rm -rf src-free src-then
exit $failed
