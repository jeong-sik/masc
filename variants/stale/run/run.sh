#!/bin/bash
# Why words are missing in pictures of the headless shell on macOS, and what keeps them there. See stale.ts. First with the
# version that a working machine has (Playwright 1.65.1), then with the newest one.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
sysctl -n hw.ncpu 2>/dev/null || nproc
rm -rf src-any; cp -R src src-any
perl -0pi -e 's/^const FLAGS = \[/export const FLAGS = [/m or die "the flags are written otherwise now"' src-any/eyes/browser.ts
bring() { (cd /tmp && limited 300 npx --yes "playwright@$1" install chromium-headless-shell) 2>&1 | grep -v '^|' | tail -2; node -e "import('./src/find-browser.ts').then(async m => console.log('drawn with', await m.findBrowser(undefined)))"; }
together() { local seconds="$1" number="$2" way; shift 2; for way in "$@"; do limited $((seconds + 150)) node run/stale.ts draw "$way" "$seconds" "$number" > "$STALE/said.$way.$number.txt" 2>&1 & done; wait; for way in "$@"; do head -4 "$STALE/said.$way.$number.txt" | cut -c1-420; done; }
for version in 1.65.1 1.66.1; do
  bring "$version"; export STALE="/tmp/stale-$version"; mkdir -p "$STALE" "$out/$version"
  together 210 1 main infinite frames
  together 210 1 mended together twice
  together 210 2 main none beyond
  echo "=== with Playwright $version"; limited 420 node run/stale.ts tell "$out/$version" 2>&1 | cut -c1-420 | tee "$out/$version/told.txt"
  echo "--- $SECONDS s"; [ "$SECONDS" -gt 1400 ] && break
done
rm -rf src-any
exit 0
