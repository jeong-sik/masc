#!/bin/bash
# How often the first pages of a browser are never drawn, with the engine as it is (two pages beside each other) and
# without the flag that mends it. All run side by side. The first argument is where results go.
set -u
out="$1"; at_work=()
for way in with without; do mkdir -p "run/$way" && cp -R serve.ts package.json tsconfig.json src data notices "run/$way/"; done
perl -pi -e "s/^  '--enable-features=BypassOutdatedSurfaceActivation',\$//" run/without/src/eyes/browser.ts
grep -q "enable-features=Bypass" run/with/src/eyes/browser.ts || { echo "the engine has no such flag"; exit 1; }
grep -q "enable-features=Bypass" run/without/src/eyes/browser.ts && { echo "the flag is still there"; exit 1; }
node run/noted.mjs run/with && node run/noted.mjs run/without || exit 1
if [ "$(uname)" = Darwin ]; then all="with.1 with.2 without.1"; else all="with.1 with.2 with.3 without.1 without.2"; fi
for one in $all; do
  perl -e 'alarm shift; exec @ARGV or die "$!"' 420 node run/standstill.ts "run/${one%%.*}" "$one" 240 "$out/$one.trace" > "$out/$one.txt" 2>&1 &
  at_work+=($!)
done
for one in "${at_work[@]}"; do wait "$one" || true; done
cat "$out"/with*.txt; rm -f "$out"/*.trace
