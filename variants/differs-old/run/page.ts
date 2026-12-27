// What is said of pixels when the page itself is changed, in a browser. Each
// change of html or body is drawn alone, and with one that the engine reads
// nothing of: first letters in another colour.
//
//   node run/page.ts /tmp/out
//
// false   a place is told to look otherwise for no reason, though the change of the page is all that was done
// told    of the drawings with other first letters, those in which something is said of them
//
// It ends with 1 when any is false, or when `position`, which moves nothing in
// most pages, keeps quiet about letters that are told where they are all that was done.
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { differ } from '../src/difference/differ.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { edit } from '../src/nodes.ts'
import { orderOf } from '../src/order.ts'
import { remember, type Remembered } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'

const out = process.argv[2] ?? '/tmp/out', LETTERS = '*::first-letter{color:#f00}'
/** What html and body lay out, and what they paint. */
const RULES: Readonly<Record<string, string>> = {
  'position': 'body{position:relative}', 'flow-root': 'body{display:flow-root}', 'column': 'body{display:flex;flex-direction:column}', 'grid': 'body{display:grid}',
  'overflow': 'body{overflow-x:hidden}', 'ground': 'body{background:#f1e4d0}', 'border': 'body{border-top:6px solid #b3261e}', 'opacity': 'body{opacity:.9}',
}
interface Text { readonly name: string; readonly html: string; readonly text: string | undefined }
const textsIn = (folder: string): Text[] => readdirSync(join(import.meta.dirname, folder)).filter(f => f.endsWith('.html')).sort().map(file => {
  const at = join(import.meta.dirname, folder, file), decided = at.replace('.html', '.txt')
  return { name: file.replace('.html', ''), html: readFileSync(at, 'utf8'), text: existsSync(decided) ? readFileSync(decided, 'utf8') : undefined }
})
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
const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts('/tmp/fonts-of-the-page'))
const sums = new Map(Object.keys(RULES).map(rule => [rule, { pages: 0, false: 0, letters: 0, told: 0 }])), notes: string[] = [], failed: string[] = []
let quiet = 0
try {
  const drawn = async (html: string, foundation: ReturnType<typeof founded>, frame: string): Promise<Remembered> => {
    const made = await hand.make({ html, lang: 'ko', foundation, parts: [], assets: new Map(), frames: [readFrame(frame)!] })
    return remember(made.shown[0]!, foundation?.values ?? new Map(), made.parts.built)
  }
  for (const [i, { name, html, text }] of [...textsIn('pages'), ...textsIn('drafts')].entries()) {
    const frame = i % 2 ? '390' : '1280'
    try {
      const foundation = founded(text), before = await drawn(html, foundation, frame)
      /** The places that are told as other without a reason, after a rule that stands behind all others. */
      const unexplained = async (rule: string) => {
        const done = edit(html, [], [{ old: '</style>', new: `${rule}</style>` }])
        if (!done.ok) throw new Error(done.why)
        return differ([before], [await drawn(done.value.sheet, foundation, frame)], done.value.marks).changes.filter(c => c.key.endsWith(' pixels'))
      }
      const seen = (await unexplained(LETTERS)).length > 0
      for (const [rule, css] of Object.entries(RULES)) {
        const sum = sums.get(rule)!, alone = await unexplained(css)
        sum.pages++
        if (alone.length) { sum.false++; notes.push(`FALSE ${name} ${frame} ${rule}: ${alone.map(c => c.say).join(' | ')}`) }
        if (!seen) continue
        sum.letters++
        if ((await unexplained(css + LETTERS)).length) sum.told++
        else if (rule === 'position') { quiet++; notes.push(`QUIET ${name} ${frame}`) }
      }
    } catch (problem) { failed.push(name); notes.push(`FAILED ${name} ${frame}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
  }
} finally { await browser.close() }
for (const [rule, sum] of sums) console.log(`${rule.padEnd(10)} ${sum.pages} pages, ${sum.false} false; other letters told in ${sum.told} of ${sum.letters}`)
for (const note of notes) console.log(note)
writeFileSync(join(out, 'page.json'), JSON.stringify({ sums: Object.fromEntries(sums), notes }))
if (failed.length || quiet || [...sums.values()].some(sum => sum.false)) process.exitCode = 1
