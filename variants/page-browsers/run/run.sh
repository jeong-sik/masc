#!/bin/bash
# The five designs of as-drawn.test.ts as Safari's engine, Firefox and Chrome draw them: the page alone, and in a site that has styles of its own.
out="$1"; mkdir -p "$out"
log() { echo "$(date +%T) $*" | tee -a "$out/steps.txt"; }
if [ "$(uname)" = Linux ]; then sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; log "fonts: $?"; fi
python3 - <<'P'
path = 'test/drawn/as-drawn.test.ts'
text = open(path, encoding='utf-8').read()
def put(old, new):
    global text
    assert text.count(old) == 1, old
    text = text.replace(old, new)
put("await rm(folder, { recursive: true, force: true })", "await rm(folder, { recursive: true, force: true })".replace("await rm", "await (await import('node:fs/promises')).cp(folder, `/tmp/pages/${Object.keys(DESIGNS).indexOf(what)}`, { recursive: true }); await rm"))
open(path, 'w', encoding='utf-8').write(text)
P
node --test --test-timeout=200000 test/drawn/as-drawn.test.ts > "$out/tests.txt" 2>&1; log "the pages: $? $(ls /tmp/pages | tr '\n' ' ')"
mkdir -p /tmp/pw && ( cd /tmp/pw && npm init -y > /dev/null && npm install --no-audit --no-fund playwright@latest > "$out/npm.txt" 2>&1; echo "$(date +%T) playwright: $? $(node -p 'require("playwright/package.json").version')" >> "$out/steps.txt"
  if [ "$(uname)" = Linux ]; then npx playwright install --with-deps webkit firefox chromium > "$out/installed.txt" 2>&1; else npx playwright install webkit firefox chromium > "$out/installed.txt" 2>&1; fi; echo "$(date +%T) browsers: $?" >> "$out/steps.txt" )
( cd /tmp/pages && python3 -m http.server 8300 > "$out/server.txt" 2>&1 & )
sleep 2
timeout 900 node run/browsers.mjs "$out" > "$out/compared.txt" 2>&1 || { command -v timeout > /dev/null || node run/browsers.mjs "$out" > "$out/compared.txt" 2>&1; }
log "compared: $?"; cat "$out/compared.txt" | cut -c1-400 | head -150; cat "$out/steps.txt"
exit 0
