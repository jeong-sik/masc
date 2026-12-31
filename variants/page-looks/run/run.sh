#!/bin/bash
# The comparison of the page with a site, which keeps every picture that it takes.
out="$1"; mkdir -p "$out"
sudo apt-get update -qq > /dev/null 2>&1; sudo apt-get install -y -qq --no-install-recommends fonts-noto-cjk fonts-noto-color-emoji > "$out/fonts.txt" 2>&1; echo "fonts: $?"
python3 - <<'P'
import re
path = 'test/drawn/as-drawn.test.ts'
text = open(path, encoding='utf-8').read()
line = "const { data } = await opened.call('Page.captureScreenshot', { format: 'png' })"
assert text.count(line) == 1
text = text.replace(line, line + "\n      await writeFile(`/tmp/out/${Object.keys(DESIGNS).indexOf(what)}.${basename(file, '.html')}.${frame.replace(' ', '-')}.png`, Buffer.from(String(data), 'base64'))")
open(path, 'w', encoding='utf-8').write(text)
P
timeout 300 node --test --test-timeout=200000 test/drawn/as-drawn.test.ts > "$out/tests.txt" 2>&1; echo "tests: $?"
sed -n '/failing tests:/,$p' "$out/tests.txt" | cut -c1-1200 | head -120; grep -E "^ℹ (tests|pass|fail|skipped)" "$out/tests.txt"
exit 0
