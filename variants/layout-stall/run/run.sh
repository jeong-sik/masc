#!/bin/bash
# How long it takes to read the layout of a page as a release does, and how often that never ends, with the engine as it is
# (no picture is taken) and with the full look at the page that it took before. The first argument is where results go.
set -u
out="$1"; mkdir -p "$out"; at_work=()
for way in now was; do mkdir -p "run/$way" && cp -R package.json tsconfig.json src data notices "run/$way/"; done
perl -pi -e 's/unseen\(job, frame, drawing => drawing\.run\(readLayout/once(job, frame, ({ drawing }) => drawing.run(readLayout/' run/was/src/studio.ts
grep -q "layout: (job, frame) => once" run/was/src/studio.ts && grep -q "layout: (job, frame) => unseen" run/now/src/studio.ts || { echo "the engine has another shape"; exit 1; }
node run/noted.mjs run/now && node run/noted.mjs run/was || exit 1
for page in tasteful-bakery tasteful-incident; do for way in was now; do timeout 100 node run/times.ts "run/$way" "$way" "scripts/planted/$page.html" 2>&1 | tail -3 | tee -a "$out/times.txt"; done; done
if [ "$(uname)" = Darwin ]; then all="now.1 was.1 was.2"; else all="now.1 now.2 was.1 was.2 was.3"; fi
for one in $all; do
  perl -e 'alarm shift; exec @ARGV or die "$!"' 900 node run/stall.ts "run/${one%%.*}" "$one" 780 "$out/$one.trace" > "$out/$one.txt" 2>&1 &
  at_work+=($!)
done
for one in "${at_work[@]}"; do wait "$one" || true; done
cat "$out"/now.*.txt "$out"/was.*.txt | tail -60; rm -f "$out"/*.trace
