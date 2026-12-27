// Draws invented pages before and after edits that nobody chose, two at a time
// and each of them alone, and keeps what is remembered of each drawing. With
// these the comparison can be worked on without a browser: it reads nothing else.
//
//   node run/facts.ts /tmp/out [pairs for each page] [seeds]
//
// Each line of PAGE-SEED.jsonl.gz is one pair. The edits are those that
// run/measure.ts of the same seed makes.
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
import { dice, pairs, type State } from './edits.ts'

const [out = '/tmp/out', many = '16', seeds = '1'] = process.argv.slice(2), PAGES = join(import.meta.dirname, 'pages')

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

mkdirSync(out, { recursive: true })
const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts('/tmp/fonts-of-the-facts')), started = performance.now()
let drawings = 0, failed = 0
try {
  const drawn = async ({ html, text }: State, frame: string): Promise<Remembered> => {
    const foundation = founded(text), made = await hand.make({ html, lang: 'en', foundation, parts: [], assets: new Map(), frames: [readFrame(frame)!] })
    drawings++
    return remember(made.shown[0]!, foundation?.values ?? new Map(), made.parts.built)
  }
  for (let seed = 1; seed <= Number(seeds); seed++) for (const [n, file] of readdirSync(PAGES).filter(f => f.endsWith('.html')).sort().entries()) {
    const page = file.replace('.html', ''), decided = join(PAGES, `${page}.txt`), from: State = { html: readFileSync(join(PAGES, file), 'utf8'), text: existsSync(decided) ? readFileSync(decided, 'utf8') : undefined }
    // In the order in which run/measure.ts rolls: all pairs, and then a frame for each.
    const roll = dice(seed * 1000 + n), befores = new Map<string, Remembered>(), kept: string[] = []
    for (const [i, { a, b, alone, both }] of pairs(from, Number(many), roll).entries()) {
      const frame = roll() < 0.4 ? '390' : '1280'
      try {
        const before = befores.get(frame) ?? await drawn(from, frame)
        befores.set(frame, before)
        kept.push(JSON.stringify({
          page, seed, i: i + 1, frame, a: a.say, b: b.say, alone, both,
          before, after: [await drawn(alone[0].state, frame), await drawn(alone[1].state, frame), await drawn(both.state, frame)],
        }))
      } catch (problem) { failed++; console.log(`FAILED ${page} ${i + 1}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
    }
    const packed = gzipSync(kept.join('\n'))
    writeFileSync(join(out, `${page}-${seed}.jsonl.gz`), packed)
    console.log(`${page} ${seed}: ${kept.length} pairs, ${packed.length} bytes`)
  }
} finally { await browser.close() }
console.log(`${drawings} drawings, ${failed} pairs failed, ${Math.round((performance.now() - started) / 1000)} s`)
if (failed || !drawings) process.exitCode = 1
