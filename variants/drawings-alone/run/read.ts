// Reads every example page as an export does, and keeps the drawings that came of it and how long the reading took.
import { readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import type { LayoutBox } from '../src/eyes/layout.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { isWords } from '../src/native/words.ts'
import { openHand } from '../src/studio.ts'

const [out, ...folders] = process.argv.slice(2) as [string, ...string[]], frame = readFrame('390')!
const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts('/tmp/design-fonts')), all: unknown[] = []
const drawn = (box: LayoutBox): readonly string[] => [...(box.drawing === undefined ? [] : [box.drawing]), ...box.kids.flatMap(kid => (isWords(kid) ? [] : drawn(kid)))]
for (const folder of folders) for (const file of (await readdir(folder)).filter(name => name.endsWith('.html')).toSorted()) {
  const html = await readFile(join(folder, file), 'utf8')
  if (!html.includes('<svg')) continue
  const job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }
  await hand.layout(job, frame)
  const times: number[] = []
  let drawings: readonly string[] = []
  for (let i = 0; i < 3; i++) { const began = performance.now(); drawings = drawn(await hand.layout(job, frame)); times.push(performance.now() - began) }
  all.push({ page: file.slice(0, -5), html, drawings })
  console.log(file.padEnd(28), `${drawings.length} drawings`.padEnd(14), `${Math.round(drawings.reduce((sum, one) => sum + one.length, 0) / 1024)} KB`.padEnd(9), `${times.toSorted((a, b) => a - b)[1]!.toFixed(0)} ms`)
}
await writeFile(out, JSON.stringify(all))
await browser.close()
