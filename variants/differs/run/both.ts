// What two engines say of the same edit: the one that is on main, whose answer
// is before.ts, and this one. Each in the parts that a Keeper reads them in.
//   node run/both.ts /tmp/out
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { differ } from '../src/difference/differ.ts'
import { told } from '../src/difference/told.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { edit } from '../src/nodes.ts'
import { orderOf } from '../src/order.ts'
import type { SheetEdit } from '../src/protocol.ts'
import { remember, type Remembered } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { differ as before } from './before.ts'

const [out = '/tmp/out'] = process.argv.slice(2), at = (file: string) => readFileSync(join(import.meta.dirname, 'pages', file), 'utf8')
const FRAMES = ['390', '1440'].map(f => readFrame(f)!)

function founded(text: string) {
  const read = readFoundation(text)
  if (!read.ok) throw new Error(JSON.stringify(read.problems))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(JSON.stringify(order))
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(JSON.stringify(settled.problems))
  return { read: read.value, values: settled.value }
}

interface Case { readonly say: string; readonly edits?: readonly SheetEdit[]; readonly text?: (text: string) => string; readonly anew?: (html: string) => string; readonly names?: readonly string[] }
const PAGE = at('menu.html'), TEXT = at('menu.txt')
const CASES: readonly Case[] = [
  { say: 'the gap between the loaves, a name of the foundation', text: t => t.replace('gap = 16px', 'gap = 28px'), names: ['gap'] },
  { say: 'the padding of a loaf, in a rule', edits: [{ old: 'padding:16px;box-shadow', new: 'padding:28px;box-shadow' }] },
  { say: 'the words of the title', edits: [{ in: 'e8', old: 'Bread that takes two days', new: 'Bread that takes two days and a night' }] },
  { say: 'a colour alone', text: t => t.replace('#a8431c', '#1b5e20'), names: ['accent'] },
  { say: 'the first price stands further left', edits: [{ in: 'e14', old: '<p class="price">', new: '<p class="price" style="margin-left:-6px">' }] },
  { say: 'a page typed anew with one line more', anew: h => h.replace('<h1>Bread', '<p>Closed next week</p><h1>Bread') },
]

const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts('/tmp/fonts-of-both')), lines: string[] = []
const say = (line: string) => { lines.push(line); console.log(line) }
try {
  const drawn = async (html: string, text: string): Promise<readonly Remembered[]> => {
    const foundation = founded(text), made = await hand.make({ html, lang: 'en', foundation, parts: [], assets: new Map(), frames: FRAMES })
    return made.shown.map(one => JSON.parse(JSON.stringify(remember(one, foundation.values, made.parts.built))) as Remembered)
  }
  const first = await drawn(PAGE, TEXT)
  for (const { say: what, edits = [], text = t => t, anew, names = [] } of CASES) {
    say(`\n## ${what}`)
    const done = edit(PAGE, [], edits)
    if (!done.ok) { say(`not made: ${done.why}`); continue }
    const after = await drawn(anew ? anew(PAGE) : done.value.sheet, text(TEXT)), marks = anew ? undefined : done.value.marks, edited = [...names, ...(anew ? ['<page>'] : done.value.edited)]
    for (const [which, by] of [['main', before], ['now', differ]] as const) {
      const started = performance.now(), { changes, same } = by(first, after, marks), { asked, followed, unasked } = told(edited, changes)
      say(`\n${which}, ${changes.length} lines in ${(performance.now() - started).toFixed(1)}ms`)
      for (const [title, all] of [['you changed', asked.map(c => c.say)], ['so', followed.map(c => c.say)], ['also, not asked for', unasked.map(c => c.say)], ['the same', same]] as const) if (all.length) { say(title); for (const line of all) say(`  ${line}`) }
    }
  }
} finally { await browser.close() }
writeFileSync(join(out, 'both.txt'), `${lines.join('\n')}\n`)
