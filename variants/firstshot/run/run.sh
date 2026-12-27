#!/bin/bash
# Why the first picture of a page that was just opened now and then never comes (Chromium 158, runs 52134596577 and
# 52136487933). All three times a phone was drawn, with a look beyond its window, and Chromium then hands the page all its
# settings anew right before the picture. This does nothing else, again and again: a page that moves and is a little longer
# than its window, and its first picture. All ways run side by side, so that each has the same busy machine.
#   beyond   as it was then, and what the browser did around a picture that never came
#   free     the same without our flag --run-all-compositor-stages-before-draw. With it Chromium waits without end for a
#            page that owes a frame, and without it for four frames.
#   as       the engine as it is: a phone without the look beyond its window, and a wider page with it
# The first argument is where results go. It ends with 1 when one of them did not come to its end.
set -u
out="$1"; failed=0; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
rm -rf src-beyond src-free; cp -R src src-beyond; cp -R src src-free
python3 - <<'PY' || exit 1
import pathlib
def change(path, old, new):
    p = pathlib.Path(path); t = p.read_text()
    assert t.count(old) == 1, f'{path} is written otherwise now: {old}'
    p.write_text(t.replace(old, new))
for way in ('beyond', 'free'): change(f'src-{way}/eyes/look.ts', 'captureBeyondViewport: !phone,', 'captureBeyondViewport: true,')
change('src-beyond/eyes/browser.ts', "    product: String(product),\n", "    product: String(product), send, listen,\n")
change('src-free/eyes/browser.ts', "  '--run-all-compositor-stages-before-draw',\n", "")
PY
diff -r src src-beyond; diff -r src src-free
nproc 2>/dev/null || sysctl -n hw.ncpu
all=()
for one in beyond.1 beyond.2 free.1 free.2 as.1 as.2; do limited 2450 node run/firstshot.mjs "$one" 2100 "$out" > "$out/$one.txt" 2>&1 & all+=("$!"); done
for one in "${all[@]}"; do wait "$one" || { echo "one ended with $?"; failed=1; }; done
for f in "$out"/*.txt; do echo "=== $(basename "$f" .txt)"; cut -c1-1200 "$f"; done
echo "=== in short"
grep -h "^in short" "$out"/*.txt
rm -rf src-beyond src-free
exit $failed
