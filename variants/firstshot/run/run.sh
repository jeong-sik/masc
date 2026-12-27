#!/bin/bash
# The first page of a browser now and then never comes to be drawn (Chromium 158, runs 52134596577, 52136487933 and
# 52143759676): it is loaded, is laid out and answers, and no picture of it ever comes. This starts browser after browser,
# opens one page in each and asks for one picture. All ways run side by side, so that each has the same busy machine.
#   bare     as it was: the first page is the one that is drawn
#   warm     the engine as it is now: an empty page is drawn first, and the page after it. Counts how often the empty one never came.
#   free     bare, without our flag --run-all-compositor-stages-before-draw
#   traced   bare, and Chromium notes what it does from its start on
# The first argument is where results go. It ends with 1 when one of them did not come to its end.
set -u
out="$1"; failed=0; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
for way in bare free traced; do rm -rf "src-$way"; cp -R src "src-$way"; done; rm -rf src-warm; cp -R src src-warm
python3 - <<'PY' || exit 1
import pathlib
def change(way, old, new):
    p = pathlib.Path(f'src-{way}/eyes/browser.ts'); t = p.read_text()
    assert t.count(old) == 1, f'{p} is written otherwise now: {old}'
    p.write_text(t.replace(old, new))
WAKING = """      // The empty page can die alone. Whoever asks next has the browser try again.
      await (awake ??= wake().catch((problem: unknown) => { awake = undefined; throw problem }))
"""
for way in ('bare', 'free', 'traced'): change(way, WAKING, "")
change('free', "  '--run-all-compositor-stages-before-draw',\n", "")
NOTED = 'cc,viz,gpu,content,browser,startup,navigation,renderer_host,renderer,benchmark,ui,disabled-by-default-viz.surface_id_flow,disabled-by-default-viz.surface_lifetime,disabled-by-default-cc.debug.scheduler'
change('traced', "`--user-data-dir=${profile}`,", "`--user-data-dir=${profile}`, '--trace-startup=" + NOTED + "', '--trace-startup-duration=12', '--trace-startup-format=json', `--trace-startup-file=${profile}/trace.json`,")
PY
for way in bare free traced; do diff -r src "src-$way"; done
nproc 2>/dev/null || sysctl -n hw.ncpu
echo "=== alone on the machine"
for one in bare.alone warm.alone bare.alone warm.alone; do limited 90 node run/firstshot.mjs "$one" 25 "$out" 2>&1 | grep -A1 "^in short"; done
all=()
for one in bare.1 bare.2 warm.1 warm.2 free.1 traced.1; do limited 2300 node run/firstshot.mjs "$one" 1950 "$out" > "$out/$one.txt" 2>&1 & all+=("$!"); done
for one in "${all[@]}"; do wait "$one" || { echo "one ended with $?"; failed=1; }; done
for f in "$out"/*.txt; do echo "=== $(basename "$f" .txt)"; cut -c1-1200 "$f"; done
echo "=== in short"
grep -h -A1 "^in short" "$out"/*.txt
rm -rf src-bare src-free src-traced src-warm
exit $failed
