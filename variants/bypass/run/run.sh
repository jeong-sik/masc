#!/bin/bash
# Whether pictures still fail to come, without and with Chromium's own mend for it. All at once, so that each way has the
# same busy machine, with twice as many programs as cores in the second round. See bypass.mjs.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
nproc 2>/dev/null || sysctl -n hw.ncpu
grep -c "BypassOutdatedSurfaceActivation" src/eyes/browser.ts
together() { local seconds="$1" one; shift; for one in "$@"; do limited $((seconds + 60)) node run/bypass.mjs "$one" "$seconds" > "$out/$one.txt" 2>&1 & done; wait; for one in "$@"; do head -7 "$out/$one.txt" | cut -c1-520; done; }
echo "=== empty pages"; together 200 main.empty.1 mended.empty.1 mended.empty.2 mended.empty.3
echo "=== all kinds"; together 400 main.empty.2 main.sheet.1 mended.empty.4 mended.sheet.1 mended.sheet.2 mended.sheet.3 mended.draft.1 mended.draft.2
echo "=== in short"; grep -h "^in short" "$out"/*.txt
exit 0
