#!/bin/bash
# Makes the engine of the package with the script that an install and a release call, twice, and looks at what came out.
set -eu
out="$1"; cd run/.tree
echo "the package of $(cat commit.txt)"
sh scripts/build-design-studio.sh
cp -R addons/design-studio/engine "$out/engine"
ls -l addons/design-studio/engine
sh scripts/build-design-studio.sh > /dev/null
diff -r addons/design-studio/engine "$out/engine" && echo "the same bytes twice"
rg_or_grep() { grep -c "$1" addons/design-studio/engine/LICENSES.txt || true; }
echo "packages with a notice: $(rg_or_grep 'https://www.npmjs.com/package/')"; echo "HarfBuzz: $(rg_or_grep 'HarfBuzz')"
# The program alone, in a folder without node_modules.
away="$(mktemp -d)"; cp addons/design-studio/engine/* "$away"; cd "$away"
cat > ask.mjs <<'JS'
// The program as it is carried: says hello, draws one page and ends.
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdirSync, writeFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { join } from 'node:path'
const here = process.cwd(), at = name => join(here, name)
for (const name of ['kept', 'drawn', 'fonts']) mkdirSync(at(name), { recursive: true })
const html = '<h1 style="font-size:64px">우체국</h1><p>편지는 하루 두 번 나갑니다.</p>', sheet = createHash('sha256').update(html).digest('hex')
mkdirSync(at(`kept/${sheet.slice(0, 2)}`), { recursive: true })
writeFileSync(at(`kept/${sheet.slice(0, 2)}/${sheet}`), html)
const child = spawn(process.execPath, [at('engine.mjs')], { stdio: ['pipe', 'pipe', 'inherit'] })
const asked = [
  { id: 1, ask: 'hello', protocol: Number(process.argv[2]), kept: at('kept'), drawn: at('drawn'), fonts: at('fonts') },
  { id: 2, ask: 'draw', draft: { lang: 'ko', order: [], sheet, parts: [], pictures: [] }, frames: ['390'], brief: '' },
]
child.stdin.write(`${JSON.stringify(asked[0])}\n`)
for await (const line of createInterface({ input: child.stdout })) {
  console.log(line.slice(0, 700))
  const next = asked[JSON.parse(line).id]
  if (next) child.stdin.write(`${JSON.stringify(next)}\n`); else child.stdin.end()
}
JS
node ask.mjs "$(sed -n 's/^export const PROTOCOL = \([0-9]*\).*/\1/p' "$OLDPWD/tools/design/src/protocol.ts")"
