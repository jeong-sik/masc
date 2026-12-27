#!/bin/bash
# Whether the test for letters below the screen notices what it is for: that test alone, three times,
# with the browser started as it was before. All of its times are expected to fail, on macOS perhaps not each.
set -u
out="$1"; noticed=0; mkdir -p "$out"
cp -R . /tmp/before
sed -i.bak 's/IsolateSandboxedIframes,CCSlimming/IsolateSandboxedIframes/' /tmp/before/src/eyes/browser.ts
cmp -s src/eyes/browser.ts /tmp/before/src/eyes/browser.ts && { echo "there was nothing to take out"; exit 1; }
for n in 1 2 3; do
  (cd /tmp/before && node --test --test-name-pattern='however far below' test/page.test.ts) > "$out/before.$n.txt" 2>&1 || noticed=$((noticed + 1))
  grep -m 2 -E 'the lines without letters|^. (pass|fail) ' "$out/before.$n.txt"
done
echo "=== as it was before, the test failed in $noticed of 3"
[ "$noticed" -gt 0 ]
