#!/bin/bash
# Opens the design studio of the dashboard in a real browser, at the commit in `commit`, with what lies in `over` laid
# on top. The first argument is where the pictures go.
set -eu
out="$1"; here="$PWD/run"; top="$(git rev-parse --show-toplevel)"; commit="$(cat "$here/commit")"
git -C "$top" fetch -q --depth 1 origin "$commit"
git -C "$top" worktree add -q --detach /tmp/site "$commit"
if [ -d "$here/over" ]; then cp -R "$here/over/." /tmp/site/; fi
cd /tmp/site/dashboard
# The walks of the design studio alone.
python3 - <<'P'
at = 'e2e/theme-gallery.mjs'
text = open(at).read()
was = "    'routes',\n  ]) {"
assert text.count(was) == 1
open(at, 'w').write(text.replace(was, "    'routes',\n  ].filter(name => name.startsWith('design'))) {"))
P
(pnpm install --frozen-lockfile && pnpm build) > "$out/build.txt" 2>&1 & build=$!
(mkdir -p /tmp/letters "$HOME/.local/share/fonts" && cd /tmp/letters && apt-get download fonts-noto-cjk && dpkg-deb -x fonts-noto-cjk_*.deb noto \
  && cp noto/usr/share/fonts/opentype/noto/NotoSansCJK-{Regular,Bold}.ttc "$HOME/.local/share/fonts/" && fc-cache "$HOME/.local/share/fonts") > "$out/letters.txt" 2>&1 & letters=$!
wait "$build" || { tail -40 "$out/build.txt"; exit 1; }
wait "$letters" || { tail -20 "$out/letters.txt"; exit 1; }
pnpm exec playwright install --with-deps chromium > "$out/browser.txt" 2>&1 || { tail -20 "$out/browser.txt"; exit 1; }
came=0
pnpm exec tsx e2e/theme-gallery.mjs --built > "$out/walk.txt" 2>&1 || came=$?
cp -R ../artifacts/dashboard/looks "$out/"
grep -v '^DESIGN_' "$out/walk.txt" | tail -80
exit "$came"
