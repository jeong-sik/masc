import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { differ } from '../src/difference/differ.ts'
import { PAGE } from '../src/difference/keys.ts'
import { told } from '../src/difference/told.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { edit } from '../src/nodes.ts'
import { orderOf } from '../src/order.ts'
import type { SheetEdit } from '../src/protocol.ts'
import { remember } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'

const out = process.argv[2] ?? '/tmp/out', DESIGNS = join(import.meta.dirname, 'designs')
interface Text { readonly html: string; readonly text: string; readonly parts: readonly { readonly name: string; readonly text: string }[]; readonly frames: readonly string[] }
function textOf(name: string): Text {
  const at = join(DESIGNS, name), parts = join(at, 'parts')
  return {
    html: readFileSync(join(at, 'page.html'), 'utf8'), text: readFileSync(join(at, 'foundation.txt'), 'utf8'), frames: readFileSync(join(at, 'frames.txt'), 'utf8').trim().split(',').slice(0, 2),
    parts: existsSync(parts) ? readdirSync(parts).map(file => ({ name: file.replace('.html', ''), text: readFileSync(join(parts, file), 'utf8') })) : [],
  }
}
function founded(text: string) {
  const read = readFoundation(text)
  if (!read.ok) throw new Error(JSON.stringify(read))
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error(JSON.stringify(order))
  const settled = settle(read.value, order.names)
  if (!settled.ok) throw new Error(JSON.stringify(settled))
  return { read: read.value, values: settled.value }
}

/** Lines of the foundation to write anew, edits of the sheet, or another draft altogether. */
interface Change { readonly of: string; readonly lines?: Readonly<Record<string, string>>; readonly edits?: readonly SheetEdit[]; readonly to?: string }
const CHANGES: Readonly<Record<string, Change>> = {
  'title-larger': { of: 'wheel-3', lines: { 'title.size': '100px..176px' } },
  'other-accent': { of: 'wheel-3', lines: { 'accent': 'oklch(0.55 0.2 20)' } },
  'less-room': { of: 'wheel-3', lines: { 'gap.section': '30px..46px' } },
  'looser-notes': { of: 'night-3', edits: [{ old: '.note{font-size:var(--note-size);line-height:1.4}', new: '.note{font-size:var(--note-size);line-height:1.9}' }] },
  'other-words': { of: 'night-3', edits: [{ old: '<span>5초에서 30초로</span>', new: '<span>5초에서 30초로, 밤에만</span>' }, { old: '<p class="huge">5,102건</p>', new: '<p class="huge">5,102건이 늦었습니다</p>' }] },
  'walks-apart': { of: 'hut-3', edits: [{ old: '.walk + .walk { margin-top: 20px; }', new: '.walk + .walk { margin-top: 48px; }' }] },
  'thicker-seam': { of: 'laundry-3', edits: [{ old: '.film i{display:block;height:8px', new: '.film i{display:block;height:20px' }] },
  'line-gone': { of: 'laundry-3', edits: [{ old: '<p class="where">우물길 12, 빨래방 「물마루」</p>', new: '' }] },
  'wheel-1-to-2': { of: 'wheel-1', to: 'wheel-2' }, 'wheel-2-to-3': { of: 'wheel-2', to: 'wheel-3' }, 'hut-2-to-3': { of: 'hut-2', to: 'hut-3' },
}

mkdirSync(out, { recursive: true })
const browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, openFonts('/tmp/fonts'))
const drawn = async ({ html, text, parts }: Text, frames: readonly string[], keep: string) => {
  const foundation = founded(text), made = await hand.make({ html, lang: 'ko', foundation, parts: parts.map(p => ({ name: p.name, html: p.text })), assets: new Map(), frames: frames.map(f => readFrame(f)!) })
  return made.shown.map((one, i) => { writeFileSync(join(out, `${keep}.${frames[i]!.replace(' ', '-')}.webp`), one.picture.data); return remember(one, foundation.values, made.parts.built) })
}
try {
  for (const [name, { of, lines = {}, edits, to }] of Object.entries(CHANGES)) {
    try {
      const was = textOf(of)
      let marks: readonly (readonly [string, string])[] | undefined, edited: string[] = Object.keys(lines), is: Text = was
      for (const [key, value] of Object.entries(lines)) is = { ...is, text: is.text.replace(new RegExp(`^(\\s*${key.replaceAll('.', '\\.')}\\s*)=.*$`, 'm'), `$1= ${value}`) }
      if (to) { is = { ...textOf(to), frames: was.frames }; edited = [PAGE] }
      else {
        const done = edit(was.html, was.parts, edits ?? [])
        if (!done.ok) throw new Error(done.why)
        is = { ...is, html: done.value.sheet, parts: done.value.parts }; marks = done.value.marks; edited = [...edited, ...done.value.edited]
      }
      const before = await drawn(was, was.frames, `${name}.before`), after = await drawn(is, was.frames, `${name}.after`), { changes, same } = differ(before, after, marks), sorted = told(edited, changes)
      writeFileSync(join(out, `${name}.json`), JSON.stringify({ frames: before.map((b, i) => ({ frame: b.frame, before: [b.width, b.height], after: [after[i]!.width, after[i]!.height] })), ...sorted, same }))
      console.log(`== ${name}: ${was.frames.join(', ')}`)
      for (const [part, all] of Object.entries(sorted)) for (const c of all) console.log(`  ${part} [${c.key}] ${c.say.slice(0, 200)}  before ${c.was?.length ?? 0}, now ${c.is?.length ?? 0}`)
    } catch (problem) { console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
  }
} finally { await browser.close() }
