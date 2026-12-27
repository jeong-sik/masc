// What it costs that a drawing can be compared with another one: a picture of
// the whole page at full size, beside all that is taken of it anyway, and what
// is kept. Over the eleven pages that damage is planted into.
//   node run/cost.ts /tmp/out
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { prints } from '../src/eyes/prints.ts'
import { findBrowser } from '../src/find-browser.ts'
import { readFrame } from '../src/frames.ts'
import { remember } from '../src/remember.ts'

const [out = '/tmp/out'] = process.argv.slice(2), FOLDER = 'scripts/planted', ROUNDS = 3, FRAMES = ['390', '1440'].map(f => readFrame(f)!)
const middle = (all: readonly number[]) => all.toSorted((a, b) => a - b)[Math.floor(all.length / 2)]!
const rows: { page: string; frame: string; all: number; more: number; before: number; now: number; zipped: number }[] = [], browser = await startBrowser((await findBrowser(undefined))!)
try {
  for (const file of readdirSync(FOLDER).filter(f => f.endsWith('.html')).sort()) {
    const { drawn, parts } = compose({ html: readFileSync(join(FOLDER, file), 'utf8'), lang: 'ko', css: '', parts: [], assets: new Map() })
    for (let round = 0; round < ROUNDS; round++) {
      const drawing = await draw(browser, drawn)
      try {
        for (const frame of FRAMES) {
          const started = performance.now(), seen = await drawing.see(frame), whole = performance.now()
          prints(await drawing.pixels(undefined, 1))
          const more = performance.now() - whole, kept = remember({ seen }, new Map(), parts.built), now = JSON.stringify(kept)
          const before = JSON.stringify({ frame: kept.frame, width: kept.width, height: kept.height, nodes: kept.nodes })
          rows.push({ page: file, frame: kept.frame, all: whole - started, more, before: before.length, now: now.length, zipped: gzipSync(now).length })
        }
      } finally { await drawing.close() }
    }
  }
} finally { await browser.close() }
writeFileSync(join(out, 'cost.json'), JSON.stringify(rows, null, 1))
for (const frame of ['390', '1440']) {
  const at = rows.filter(r => r.frame === frame), told = (what: 'all' | 'more' | 'before' | 'now' | 'zipped') => Math.round(middle(at.map(r => r[what])))
  console.log(`${frame}: looked at in ${told('all')}ms, of which the picture at full size takes ${told('more')}ms (at most ${Math.round(Math.max(...at.map(r => r.more)))}ms); kept ${told('before')} bytes before, ${told('now')} now, ${told('zipped')} zipped; the middle of ${at.length}`)
}
