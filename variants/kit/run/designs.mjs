// node run/designs.mjs OUT: nine drafts that models had made with parts, on their pages and beside each other. What is found wrong on the
// sheet and not on the page is either a fault that the page hides or a false alarm, and has to be looked at.
import { mkdir, readdir, readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { nameOf } from '../src/frames.ts'
import { markOf } from '../src/parts/sheet.ts'
import { openHand } from '../src/studio.ts'
import { browser, decide, drawn, faultsOf, jobOf, part, partsIn, PLAIN, say, sheetsIn } from './common.mjs'

const out = process.argv[2], DESIGNS = join(import.meta.dirname, 'designs')
await mkdir(out, { recursive: true })
const eyes = await browser(), hand = openHand(eyes, PLAIN)
for (const name of (await readdir(DESIGNS)).sort()) await part(name, async () => {
  const folder = join(DESIGNS, name), read = file => readFile(join(folder, file), 'utf8')
  const frames = (await read('frames.txt')).trim().split(',').map(f => f.trim()), isDark = frames.some(f => f.endsWith(' dark')), isLight = frames.some(f => !f.endsWith(' dark'))
  const draft = { page: await read('page.html'), parts: await partsIn(join(folder, 'parts')), foundation: decide(await read('foundation.txt'), name) }
  let began = performance.now()
  await hand.make(jobOf(draft, ...frames))
  const alone = Math.round(performance.now() - began)
  const made = await drawn(hand, out, name, jobOf(draft, ...frames, ...(isLight ? ['parts'] : []), ...(isDark ? ['parts dark'] : [])))
  say(`  its page alone took ${alone} ms`)
  // By what it says without the places, a fault of the page is the same on the sheet.
  const bare = line => line.replace(/\b(e\d+|[a-z][\w-]*-[\w-]+)(:[\w:]+)?(\/e\d+)*/g, '#').replace(/^[^:]*(parts|\d{3,4})( dark)?[^:]*: /, '')
  const known = new Set(made.shown.filter(s => !s.parts).flatMap(s => faultsOf(s.seen)).map(bare))
  for (const { seen, parts: { kit } } of sheetsIn(made)) {
    const alone = faultsOf(seen).filter(line => !known.has(bare(line)))
    say(`  at ${nameOf(seen.frame)} alone: ${alone.length}${alone.map(line => `\n    ALONE  ${line}`).join('')}`)
    say(`  its rows: ${kit.rows.map(row => `${markOf(row)} from ${row.at}`).join(', ')}`)
  }
})
await eyes.close()
