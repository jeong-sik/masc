#!/bin/bash
# How often a drawing never comes, with the engine as it is and without the flag that mends that. Two of each run beside
# each other, so that both meet the same busy machine. The first argument is where results go.
set -u
out="$1"; at_work=()
for way in with without; do mkdir -p "run/$way" && cp -R serve.ts package.json tsconfig.json src data notices "run/$way/"; done
perl -pi -e "s/^  '--enable-features=BypassOutdatedSurfaceActivation',\$//" run/without/src/eyes/browser.ts
grep -q "enable-features=Bypass" run/with/src/eyes/browser.ts || { echo "the engine has no such flag"; exit 1; }
grep -q "enable-features=Bypass" run/without/src/eyes/browser.ts && { echo "the flag is still there"; exit 1; }
for one in with.1 without.1 with.2 without.2; do
  perl -e 'alarm shift; exec @ARGV or die "$!"' 420 node run/stall.ts "run/${one%%.*}" "$one" 200 > "$out/$one.txt" 2>&1 &
  at_work+=($!)
done
for one in "${at_work[@]}"; do wait "$one" || true; done
cat "$out"/with.*.txt "$out"/without.*.txt
