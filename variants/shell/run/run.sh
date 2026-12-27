#!/bin/bash
# The same questions as in `bypass` and `passed`, asked of the headless shell that Playwright brings. The engine takes it
# before an installed Chrome, so where Playwright is at home it is the one that draws. All runs before this one drew with Chrome.
set -u
out="$1"; mkdir -p "$out"
limited() { perl -e 'alarm shift; exec @ARGV or die "$!"' "$@"; }
if [ "$(uname)" = Linux ]; then { sudo apt-get update -qq && sudo apt-get install -y -qq fonts-noto-cjk; } > /tmp/apt.log 2>&1 || tail -5 /tmp/apt.log; fi
# A Chromium that is not installed by a package may not make the namespaces that its own sandbox needs, unless this machine is told so.
[ "$(uname)" = Linux ] && sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
nproc 2>/dev/null || sysctl -n hw.ncpu
(cd /tmp && limited 300 npx --yes playwright@latest install --with-deps chromium-headless-shell) 2>&1 | grep -v '^|' | tail -6
node -e "import('./src/find-browser.ts').then(async m => console.log('drawn with', await m.findBrowser(undefined)))"
case "$(node -e "import('./src/find-browser.ts').then(async m => console.log(await m.findBrowser(undefined)))")" in *headless*shell*) ;; *) echo "that is no headless shell"; exit 1 ;; esac
together() { local file="$1" seconds="$2" one; shift 2; for one in "$@"; do limited $((seconds + 200)) node "run/$file" "$one" "$seconds" "$out" > "$out/$one.txt" 2>&1 & done; wait; for one in "$@"; do head -8 "$out/$one.txt" | cut -c1-420; done; }
echo "=== empty pages"; together bypass.mjs 200 main.empty.1 mended.empty.1 main.empty.2 mended.empty.2
echo "=== what is in the pictures"; limited 400 node run/passed.ts first.1 1 "$out" 2>&1 | cut -c1-400
together passed.ts 600 mended.1 mended.2 main.1 none.1 none.2
echo "=== all tests"; limited 900 node --test --test-timeout=300000 'test/**/*.test.ts' > "$out/tests.txt" 2>&1; echo "== they ended with $?"
grep -E '^. (tests|pass|fail|skipped|cancelled|duration_ms) ' "$out/tests.txt" | tr '\n' ' '; echo; sed -n '/failing tests/,$p' "$out/tests.txt" | cut -c1-300 | head -60
echo "=== in short"; grep -h "^in short" "$out"/*.txt | cut -c1-600
exit 0
