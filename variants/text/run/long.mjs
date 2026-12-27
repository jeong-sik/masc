// How long an answer about a long list takes, and how much memory, without the drawing.
import { readFileSync } from 'node:fs'
import { differ } from '../src/difference/differ.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { readFrame } from '../src/frames.ts'
import { edit } from '../src/nodes.ts'
import { remember } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
const [file, edits] = process.argv.slice(2), html = readFileSync(file, 'utf8'), done = edit(html, [], JSON.parse(edits))
if (!done.ok) throw new Error(done.why)
const browser = await startBrowser(await findBrowser(undefined)), hand = openHand(browser, openFonts('/tmp/fonts'))
try {
  const facts = async html => { const { shown, parts } = await hand.make({ html, lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames: [readFrame('390')] }); return JSON.parse(JSON.stringify(remember(shown[0], new Map(), parts.built))) }
  const before = await facts(html), after = await facts(done.value.sheet), heap = process.memoryUsage().heapUsed
  const started = performance.now(), { changes } = differ([before], [after], done.value.marks)
  console.log(`${before.nodes.length} elements: the answer took ${Math.round(performance.now() - started)} ms, ${changes.length} lines; at most ${Math.round(process.resourceUsage().maxRSS / 1024)} MB of memory, ${Math.round(heap / 1e6)} MB before it`)
} finally { await browser.close() }
