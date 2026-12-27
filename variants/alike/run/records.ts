// Draws every page of run/pages and keeps what is remembered of each drawing,
// so that a measure of how alike two drawings are can be worked on without a
// browser.
//
//   node run/records.ts /tmp/out SHARD OF
//
// GROUP/NAME.json.gz holds a record for each frame, NAME.colours.json the
// colours of each picture by the area they cover, and beside them lies a small
// picture of each.
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { gzipSync } from 'node:zlib'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { orderOf } from '../src/order.ts'
import { remember, type Remembered } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'

const [out = '/tmp/out', shard = '0', of = '1'] = process.argv.slice(2), PAGES = join(import.meta.dirname, 'pages')

/** At which sizes the pages of a group are drawn. */
function framesOf(group: string, name: string): string[] {
  if (name.startsWith('laundry')) return ['1080x1350']
  // As the run `drafts` drew them.
  if (group === 'arms' && name.endsWith('-poster')) return [/^(plain|tasteful)-/.test(name) ? '1123x1587' : '1123x1588']
  return group === 'models' || group === 'wear' || group === 'arms' ? ['390', '1440'] : ['390', '1280', '1440']
}

function founded(text: string | undefined) {
  if (text === undefined) return undefined
  const read = readFoundation(text)
  if (!read.ok) throw new Error(read.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(JSON.stringify(order))
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(settled.problems.map(p => `${p.line}: ${p.why}`).join('\n'))
  return { read: read.value, values: settled.value }
}

const all = readdirSync(PAGES).sort().flatMap(group => readdirSync(join(PAGES, group)).filter(f => f.endsWith('.html')).sort().map(f => ({ group, name: f.replace(/\.html$/, '') }))).filter((_, i) => i % Number(of) === Number(shard))
const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts(`/tmp/fonts-${shard}`))
let kept = 0, failed = 0
try {
  for (const { group, name } of all) {
    const started = performance.now(), page = join(PAGES, group, `${name}.html`), decided = join(PAGES, group, `${name}.txt`)
    try {
      const foundation = founded(existsSync(decided) ? readFileSync(decided, 'utf8') : undefined), lang = /pricing|energy|diesel/.test(name) ? 'en' : 'ko'
      const made = await hand.make({ html: readFileSync(page, 'utf8'), lang, foundation, parts: [], assets: new Map(), frames: framesOf(group, name).map(f => readFrame(f)!) })
      const records: Record<string, Remembered> = {}, colours: Record<string, readonly (readonly [string, number])[]> = {}
      mkdirSync(join(out, group), { recursive: true })
      for (const shown of made.shown) {
        const record = remember(shown, foundation?.values ?? new Map(), made.parts.built)
        records[record.frame] = record
        colours[record.frame] = shown.seen.palette.map(patch => [patch.hex, patch.share] as const)
        writeFileSync(join(out, group, `${name}.${record.frame}.webp`), shown.glance)
      }
      writeFileSync(join(out, group, `${name}.json.gz`), gzipSync(JSON.stringify(records)))
      writeFileSync(join(out, group, `${name}.colours.json`), JSON.stringify(colours))
      kept++
      console.log(`${group}/${name}: ${Object.values(records).map(r => `${r.frame} ${r.width}x${r.height}, ${r.nodes.length} elements`).join('; ')}, ${Math.round((performance.now() - started) / 1000)} s`)
    } catch (problem) { failed++; console.log(`FAILED ${group}/${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
  }
} finally { await browser.close() }
console.log(`${kept} pages kept, ${failed} failed`)
if (failed || !kept) process.exitCode = 1
