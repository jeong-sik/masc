#!/bin/bash
# How often the first picture of a page that was just opened never comes, whether that has to do with our flag
# --run-all-compositor-stages-before-draw (with it Chromium waits without end for a page that owes a frame, without it
# for four frames), and what brings the picture after all. All ways run side by side, so that each has the same busy
# machine. The first argument is where results go. It ends with 1 when one of them did not come to its end.
#   as       the engine as it is
#   traced   the same, and what the browser did around a picture that never came
#   free     without that flag
#   surface  with the other way that Chromium has for pictures (CDPScreenshotNewSurface, off by itself)
set -u
out="$1"; failed=0; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
rm -rf src-traced src-free; cp -R src src-traced; cp -R src src-free
python3 - <<'PY' || exit 1
import pathlib
def change(path, old, new):
    p = pathlib.Path(path); t = p.read_text()
    assert t.count(old) == 1, f'{path} is written otherwise now: {old}'
    p.write_text(t.replace(old, new))
change('src-traced/eyes/browser.ts', "    product: String(product),\n", "    product: String(product), send, listen,\n")
change('src-free/eyes/browser.ts', "  '--run-all-compositor-stages-before-draw',\n", "")
PY
diff -r src src-traced; diff -r src src-free
nproc 2>/dev/null || sysctl -n hw.ncpu
all=()
for one in as.1 traced.1 traced.2 free.1 free.2 surface.1; do limited 1500 node run/firstshot.mjs "$one" 1200 "$out" > "$out/$one.txt" 2>&1 & all+=("$!"); done
for one in "${all[@]}"; do wait "$one" || { echo "one ended with $?"; failed=1; }; done
for f in "$out"/*.txt; do echo "=== $(basename "$f" .txt)"; cut -c1-1200 "$f"; done
echo "=== in short"
grep -h "^in short" "$out"/*.txt
rm -rf src-traced src-free
exit $failed
