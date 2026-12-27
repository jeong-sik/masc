#!/bin/bash
# Whether words stay in the pictures of a page when its window is as large as the page from the first picture to the last,
# and what that does to the time. See stale.ts. With the headless shell of Playwright 1.65.1, which a working machine has.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
more=""
if [ "$(uname)" = Linux ]; then
  { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log
  # A Chromium that no package has installed may not make the namespaces of its own sandbox, unless this machine is told so.
  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0; more="--with-deps"
fi
sysctl -n hw.ncpu 2>/dev/null || nproc
rm -rf src-any; cp -R src src-any
perl -0pi -e 's/^const FLAGS = \[/export const FLAGS = [/m or die "the flags are written otherwise now"' src-any/eyes/browser.ts
(cd /tmp && limited 300 npx --yes playwright@1.65.1 install $more chromium-headless-shell) 2>&1 | grep -v '^|' | tail -2
node -e "import('./src/find-browser.ts').then(async m => console.log('drawn with', await m.findBrowser(undefined)))"
export STALE=/tmp/held SHOWN=boxes,night,glass; mkdir -p "$STALE"
together() { local seconds="$1" number="$2" way; shift 2; for way in "$@"; do limited $((seconds + 150)) node run/stale.ts draw "$way" "$seconds" "$number" > "$STALE/said.$way.$number.txt" 2>&1 & done; wait; for way in "$@"; do head -4 "$STALE/said.$way.$number.txt" | cut -c1-420; done; }
if [ "$(uname)" = Linux ]; then
  for number in 1 2 3; do together 230 $number main mended held loose; done
  SHOWN=tall together 230 4 mended held loose plain
else
  together 210 1 main mended held
  together 210 2 main held loose
  together 210 3 mended held plain
  together 210 4 main held plain
fi
echo "=== in short"; limited 420 node run/stale.ts tell "$out" 2>&1 | cut -c1-420 | tee "$out/told.txt"
echo "--- $SECONDS s"
rm -rf src-any
exit 0
