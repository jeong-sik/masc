#!/bin/bash
# The engine as it is (run/old) against one whose browser keeps no spare programs. The first argument is where results go.
set -u
mkdir -p run/old && cp -R serve.ts package.json tsconfig.json src data notices run/old/
perl -pi -e 's/--disable-features=IsolateSandboxedIframes,CCSlimming/--disable-features=IsolateSandboxedIframes,CCSlimming,SpareRendererForSitePerProcess/' src/eyes/browser.ts
grep -q "CCSlimming,SpareRendererForSitePerProcess'" src/eyes/browser.ts || { echo "the flags are written otherwise"; exit 1; }
perl -e 'alarm shift; exec @ARGV or die "$!"' 200 node run/spare.ts 2>&1 | tee "$1/spare.txt"
perl -e 'alarm shift; exec @ARGV or die "$!"' 60 node run/linger.ts 2>&1 | head -4 | tee -a "$1/spare.txt"
