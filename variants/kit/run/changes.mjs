// node run/changes.mjs OUT: what is told of the parts after an edit, as the add-on asks for it: what was asked for, what followed, what nobody
// asked for, and what is the same. And whether a cell that only gave way has the same picture at its new place.
import { mkdir } from 'node:fs/promises'
import { differ } from '../src/difference/differ.ts'
import { told } from '../src/difference/told.ts'
import { edit } from '../src/nodes.ts'
import { remember } from '../src/remember.ts'
import { openHand } from '../src/studio.ts'
import { browser, jobOf, part, PLAIN, say, setIn } from './common.mjs'

const out = process.argv[2]
await mkdir(out, { recursive: true })
const eyes = await browser(), hand = openHand(eyes, PLAIN), set = await setIn('look-a'), other = await setIn('look-b')
const factsOf = async (draft, frames) => { const made = await hand.make(jobOf(draft, ...frames)); return made.shown.map(one => JSON.parse(JSON.stringify(remember(one, draft.foundation.values, one.built)))) }
const known = new Map()
const before = async frames => { const key = frames.join(); if (!known.has(key)) known.set(key, await factsOf(set, frames)); return known.get(key) }

/** Cells that lie elsewhere now, and those of them that look as they did. */
function gaveWay(olds, news) {
  const all = olds.flatMap((was, i) => Object.entries(was.spots ?? {}).flatMap(([mark, had]) => { const has = news[i].spots?.[mark]; return has ? [{ mark, had, has }] : [] }))
  const moved = all.filter(({ had, has }) => had.x !== has.x || had.y !== has.y), lookSo = moved.filter(({ had, has }) => had.print && had.print === has.print), stayed = all.filter(one => !moved.includes(one))
  const others = moved.filter(one => !lookSo.includes(one)).map(one => one.mark)
  say(`  ${all.length} cells are on both; ${moved.length} lie elsewhere, and ${lookSo.length} of these look as they did${others.length ? `, but not ${others.slice(0, 12).join(', ')}${others.length > 12 ? ` and ${others.length - 12} more` : ''}` : ''}; ${stayed.filter(({ had, has }) => had.print === has.print).length} of the ${stayed.length} others look as they did`)
}
async function changed(name, frames, { edits = [], page, parts = p => p, foundation = set.foundation, isTyped = page !== undefined }) {
  await part(`${name}, at ${frames.join(' and ')}`, async () => {
    const olds = await before(frames), done = edit(set.page, set.parts.map(p => ({ name: p.name, text: p.html })), edits)
    if (!done.ok) throw new Error(`change ${done.edit + 1}: ${done.why}`)
    const { value } = done, next = { page: page ?? value.sheet, parts: parts(value.parts.map(p => ({ name: p.name, html: p.text }))), foundation }
    const news = await factsOf(next, frames), began = performance.now(), { changes, same } = differ(olds, news, isTyped ? undefined : value.marks), took = performance.now() - began
    const names = [...new Set([...set.foundation.values.keys(), ...foundation.values.keys()])].filter(n => set.foundation.values.get(n)?.text !== foundation.values.get(n)?.text)
    const { asked, followed, unasked } = told([...names, ...(isTyped ? ['<page>'] : value.edited)], changes)
    say(`  asked ${asked.length}, followed ${followed.length}, UNASKED ${unasked.length}; ${Math.round(took)} ms`)
    gaveWay(olds, news)
    for (const [of, all, most] of [['asked', asked, 14], ['followed', followed, 20], ['UNASKED', unasked, 40]]) {
      for (const { key, because, say: line } of all.slice(0, most)) say(`    ${of} [${key}] ${line.slice(0, 420)}   <- ${because.slice(0, 6).join(', ')}${because.length > 6 ? ' …' : ''}`)
      if (all.length > most) say(`    and ${all.length - most} more ${of}: ${all.slice(most, most + 40).map(c => c.key).join(', ')}`)
    }
    for (const line of same) say(`    the same: ${line.slice(0, 420)}`)
  })
}
const PARTS = ['parts'], ALL = ['390', '1440', 'parts']
const inButton = (old, now) => ({ edits: [{ in: 'act-button', old, new: now }] })
const POINTED = inButton('.act:hover { background: var(--paper-alt) }', '.act:hover { background: var(--rule) }'), WORDS = { edits: [{ old: '<act-button>시간 바꾸기', new: '<act-button>시간 고치기' }] }

await changed('nothing', PARTS, {})
await changed('another colour under the pointer', PARTS, POINTED)
await changed('another colour under the pointer', ['parts', 'parts dark'], POINTED)
await changed('another colour under the pointer', ALL, POINTED)
await changed('more room in the buttons', PARTS, inButton('padding: .65em 1.1em', 'padding: .8em 1.4em'))
await changed('buttons so high that all below them gives way', PARTS, inButton('padding: .65em 1.1em', 'padding: 2.4em 1.1em'))
await changed('buttons too wide for a column', PARTS, inButton('padding: .65em 1.1em', 'padding: .65em 4em'))
await changed('another ring', PARTS, { edits: [{ in: 'text-field', old: 'outline: 3px solid var(--accent)', new: 'outline: 3px dashed var(--ink)' }] })
await changed('other words in a button', PARTS, WORDS)
await changed('other words in a button', ALL, WORDS)
await changed('one more kind of button before all others', PARTS, { edits: [{ put: '<act-button kind="ghost">더 보기</act-button>', where: 'before', of: 'e1' }] })
await changed('one more kind of button before all others', ALL, { edits: [{ put: '<act-button kind="ghost">더 보기</act-button>', where: 'before', of: 'e1' }] })
await changed('one kind of button fewer', PARTS, { edits: [{ old: '<act-button>시간 바꾸기</act-button> ', new: '' }] })
await changed('buttons that nobody can press any more', PARTS, { edits: [{ in: 'act-button', old: '<button class="act {kind} {size}" type="{type=button}"><slot></slot></button>', new: '<span class="act {kind} {size}"><slot></slot></span>' }] })
await changed('the other look', PARTS, { foundation: other.foundation })
await changed('the other look', ALL, { foundation: other.foundation })
await changed('typed anew as it was', PARTS, { page: set.page })
await changed('typed anew with other words', PARTS, { page: set.page.replace('<act-button>시간 바꾸기', '<act-button>시간 고치기') })
await changed('typed anew without one part', PARTS, { page: set.page.replace(/<find-one[^]*?<\/find-one>\n/g, ''), parts: all => all.filter(p => p.name !== 'find-one') })
await changed('typed anew without one part', ALL, { page: set.page.replace(/<find-one[^]*?<\/find-one>\n/g, ''), parts: all => all.filter(p => p.name !== 'find-one') })
await eyes.close()
