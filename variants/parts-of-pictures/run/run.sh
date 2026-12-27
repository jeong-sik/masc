#!/bin/bash
# Whether the mend for pages that were never drawn costs any picture a part of it. Pages are drawn again and again with
# and without the mend, for the same time, and every picture is held against the one that most have. With the headless
# shell 161 on Ubuntu one of 16 drawings of a page of 16,000 points had lost a row of words with it, and none of 8 without
# it (run 52166701735), which says nothing yet. First with an installed Chrome, then with the headless shell that a
# working machine has. See stale.ts.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
if [ "$(uname)" = Linux ]; then
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
  # A Chromium that no package has installed may not make the namespaces of its own sandbox, unless this machine is told so.
  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
fi
sysctl -n hw.ncpu 2>/dev/null || nproc
rm -rf src-any; cp -R src src-any
perl -0pi -e 's/^const FLAGS = \[/export const FLAGS = [/m or die "the flags are written otherwise now"' src-any/eyes/browser.ts
export SHOWN=tall,sheet,glass TELLING=240
for which in chrome shell; do
  if [ $which = shell ]; then (cd /tmp && limited 300 npx --yes playwright@1.65.1 install --with-deps chromium-headless-shell) 2>&1 | grep -v '^|' | tail -2; fi
  node -e "import('./src/find-browser.ts').then(async m => console.log('drawn with', await m.findBrowser(undefined)))"
  export STALE="/tmp/whole-$which"; mkdir -p "$STALE" "$out/$which"; node run/stale.ts cells
  for one in "main 1" "mended 1" "main 2" "mended 2"; do set -- $one; limited 800 node run/stale.ts draw "$1" 640 "$2" > "$STALE/said.$1.$2.txt" 2>&1 & done; wait
  head -4 "$STALE"/said.*.txt | cut -c1-420
  echo "=== $which"; limited 320 node run/stale.ts tell "$out/$which" 2>&1 | cut -c1-420 | tee "$out/$which/told.txt"
  echo "--- $SECONDS s"
done
rm -rf src-any
exit 0
