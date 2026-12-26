// What an edit is answered with, from the edit to the changes in their parts, as
// the add-on asks for it.
import assert from 'node:assert/strict'
import { test, type TestContext } from 'node:test'
import { told as sorted } from '../src/difference/told.ts'
import type { Draft, SheetEdit } from '../src/protocol.ts'
import { drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }

interface Page { readonly html: string; readonly foundation?: string; readonly parts?: Readonly<Record<string, string>> }
/** `html` is the page typed anew, `foundation` another one. */
interface Change { readonly edits?: readonly SheetEdit[]; readonly html?: string; readonly foundation?: string }

/** Draws a page, and then what becomes of it by a change. */
async function studio(t: TestContext, { html, foundation, parts = {} }: Page, frames: readonly string[]) {
  const { hello, told, kept, drawn } = await start(t)
  await hello()
  const keep = (pieces: readonly { readonly name: string; readonly text: string }[]) => Promise.all(pieces.map(async p => ({ name: p.name, text: await kept.put(p.text) })))
  // In these foundations each name is made of names above it.
  const decided = async (text: string) => { const read = await told({ ask: 'read', text }); return { foundation: read, order: read.lines.map(l => l.key) } }
  const factsOf = async (draft: Draft) => (await told({ ask: 'draw', draft, frames, brief: '' })).frames.map(f => f.facts)
  const pieces = Object.entries(parts).map(([name, text]) => ({ name, text }))
  const first: Draft = { lang: 'en', order: [], pictures: [], sheet: await kept.put(html), parts: await keep(pieces), ...(foundation ? await decided(foundation) : {}) }
  const before = await factsOf(first)
  return {
    facts: async () => (await Promise.all(before.map(name => drawn.get(name)))).map(bytes => bytes!.toString('utf8')),
    async after(change: Change) {
      const made = await told({ ask: 'edit', sheet: first.sheet, parts: first.parts, edits: change.edits ?? [] }), typed = change.html !== undefined
      const next: Draft = { ...first, sheet: await kept.put(change.html ?? made.sheet), parts: await keep(made.parts), ...(change.foundation ? await decided(change.foundation) : {}) }
      const { changes, same } = await told({ ask: 'differ', before, after: await factsOf(next), ...(typed ? {} : { marks: made.marks }) })
      const names = next.order.filter(name => { const [was, is] = [first, next].map(d => d.foundation?.lines.find(l => l.key === name)?.text); return was !== is })
      return { changes, same, ...sorted([...names, ...(typed ? ['page'] : made.edited)], changes) }
    },
  }
}
const keys = (all: readonly { readonly key: string }[]) => all.map(c => c.key)

const VALUES = `foundation bread
colour
  ink = #2a1c12
  accent = #b3401a
scale
  title.size = 28px..44px
space
  gap = 8px
  room = gap * 3`
const WIDE = '@media (min-width:900px){main{padding:48px}}'
const BREAD = `<style>
body{margin:0;color:var(--ink)} main{padding:16px;container-type:inline-size}
h1{font-size:var(--title-size);margin:0 0 var(--room)}
.days{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:var(--gap)}
@container (min-width:340px){.days{padding:6px}}
h1::after{content:"";position:absolute;left:0;top:4px;width:40px;height:4px;background:var(--accent)}
.since{float:left;width:60px;height:60px;display:grid;place-items:center}
.note{color:var(--accent)} table:has(em){margin-top:20px}
${WIDE}
</style>
<main>
  <h1>Slow bread</h1>
  <section class="days"><day-card day="Thu">60 loaves</day-card><day-card day="Fri">80 loaves</day-card></section>
  <table><tr><td>Thu</td><td>Rye</td></tr><tr><td>Fri</td><td>Fig</td></tr></table>
  <div><aside class="since">Since 1987</aside><p class="note">Order a day before.</p></div>
  <p>We bake three days a week, in an oven that a neighbour built from the bricks of an old mill. What is left on Saturday goes to the school across the street.</p>
</main>`
const CARD = '<style>.card{border:1px solid var(--ink);padding:var(--gap)}</style><article class="card"><day-name of="{day}"></day-name> <slot></slot></article>'

test('whatever comes of a change leads back to it', PATIENT, async t => {
  const { after } = await studio(t, { html: BREAD, foundation: VALUES, parts: { 'day-card': CARD, 'day-name': '<b>{of}</b>' } }, ['390', '1200'])
  const changes: Readonly<Record<string, Change>> = {
    'a name that another is made of': { foundation: VALUES.replace('gap = 8px', 'gap = 14px') },
    // It leaves less room to what is measured by it, and no room for two cards beside each other.
    'a rule of the sheet': { edits: [{ old: 'main{padding:16px', new: 'main{padding:50px' }] },
    'the styles of the page itself': { edits: [{ old: 'body{margin:0', new: 'body{margin:0;padding:12px' }] },
    'a rule that is for others now': { edits: [{ old: '.note{', new: 'td{' }] },
    'a margin that reaches out of what holds it': { edits: [{ old: '.note{', new: '.note{margin-bottom:40px;' }] },
    'room beside words that nobody sees a box around': { edits: [{ old: 'h1{font-size', new: 'h1{padding-left:20px;font-size' }] },
    'words that stand at another place in their box': { edits: [{ old: 'place-items:center', new: 'place-items:start' }] },
    'something that words run around': { edits: [{ old: 'width:60px', new: 'width:160px' }] },
    'what the styles draw beside an element': { edits: [{ old: 'left:0', new: 'left:30px' }] },
    'a longer title': { edits: [{ in: 'e2', old: 'Slow bread', new: 'Bread that rises slowly for two whole days' }] },
    'an element that is new': { edits: [{ put: '<p>Closed on Monday</p>', where: 'before', of: 'e3' }] },
    'one that is gone': { edits: [{ remove: 'e2' }] },
    'one that was moved': { edits: [{ move: 'e13', where: 'before', of: 'e2' }] },
    'one that holds now what held it': { edits: [{ move: 'e14', where: 'before', of: 'e13' }, { move: 'e13', where: 'last', of: 'e14' }] },
    'a cell of a table whose tbody nobody wrote': { edits: [{ in: 'e9', old: 'Rye', new: 'Rye with a little honey' }] },
    'an element that a rule looks for in another': { edits: [{ put: '<em>new</em>', where: 'last', of: 'e9' }] },
    'what a part is given and hands on': { edits: [{ in: 'e4', old: 'Thu', new: 'Thursday morning' }] },
    'the markup of a part': { edits: [{ in: 'day-card', old: '</day-name>', new: '</day-name> <em>soon</em>' }] },
    'the styles of a part': { edits: [{ in: 'day-card', old: 'padding:var(--gap)', new: 'padding:20px' }] },
    'a page typed anew': { html: BREAD.replace('<h1>Slow', '<p>Closed on Monday</p><h1>Slower') },
    'a page typed anew in its styles alone': { html: BREAD.replace('main{padding:16px', 'main{padding:50px') },
    'a page typed anew with its rules in another order': { html: BREAD.replace(WIDE, '').replace('body{', `${WIDE} body{`) },
  }
  for (const [name, change] of Object.entries(changes)) await t.test(name, async () => {
    const { asked, unasked } = await after(change)
    assert.ok(asked.length > 0)
    // Two that are no longer in line are the exception, and have a test of their own.
    assert.deepEqual(unasked.filter(c => !/ (left|right|centre|top|bottom|middle|baseline)$/.test(c.key)), [])
  })
})

const SPACES = 'foundation list\nspace\n  day = 60px\n  gap = 8px'
const LIST = `<style>p{display:flex;margin:0}</style><main>
<p><b style="min-width:var(--day)">Thu</b><span style="margin-left:var(--gap)">4,000</span></p>
<p><b style="min-width:60px">Fri</b><span style="margin-left:8px">5,000</span></p></main>`
/** The prices of both days, which stand below each other. */
const PRICES = 'e4 e7 left'

test('a line that broke was not asked for, unless one of its two elements was changed itself', PATIENT, async t => {
  const { after } = await studio(t, { html: LIST, foundation: SPACES }, ['390'])
  const pushed: readonly Change[] = [{ edits: [{ in: 'e3', old: 'Thu', new: 'Thursday morning' }] }, { foundation: SPACES.replace('day = 60px', 'day = 90px') }]
  for (const change of pushed) {
    const { followed, unasked } = await after(change)
    assert.deepEqual(keys(unasked), [PRICES])
    assert.ok(keys(followed).includes('e4 place'))
  }
  const itself: readonly Change[] = [{ foundation: SPACES.replace('gap = 8px', 'gap = 20px') }, { edits: [{ in: 'e4', old: 'var(--gap)', new: '30px' }] }]
  for (const change of itself) {
    const { followed, unasked } = await after(change)
    assert.deepEqual(unasked, [])
    assert.ok(keys(followed).includes(PRICES))
  }
  assert.deepEqual((await after({ edits: [{ move: 'e4', where: 'before', of: 'e3' }] })).unasked, [])
})

test('two drawings of a page are the same, and what looks otherwise without a reason is told', PATIENT, async t => {
  const { after } = await studio(t, { html: LIST, foundation: SPACES }, ['390']), again = await after({})
  assert.deepEqual(again.changes, [])
  assert.ok(again.same.length > 0)
  // Nothing reads the first letter of an element on its own.
  const { asked, unasked } = await after({ edits: [{ old: 'margin:0}', new: 'margin:0} span::first-letter{color:#f00}' }] })
  assert.deepEqual(keys(asked), ['<style>'])
  assert.ok(unasked.length > 0)
  for (const { key } of unasked) assert.match(key, / pixels$/)
})

test('the facts of a drawing, which are kept for good, hold no picture and no style sheet', PATIENT, async t => {
  const picture = `data:image/png;base64,${'A'.repeat(5000)}needle`
  const html = `<style>/* needle */ main{background:url(${picture})}</style><main><img src="${picture}" alt="a loaf"><loaf-card photo="${picture}"></loaf-card></main>`
  const { facts } = await studio(t, { html, parts: { 'loaf-card': '<figure><img src="{photo}" alt="a loaf"></figure>' } }, ['390'])
  for (const text of await facts()) assert.ok(!text.includes('needle'))
})

test('a page that nests deeper than a function can call itself is told like any other', PATIENT, async t => {
  const DEEP = 3000, { after } = await studio(t, { html: `${'<div>'.repeat(DEEP)}bread${'</div>'.repeat(DEEP)}` }, ['390'])
  const { asked, followed, unasked } = await after({ edits: [{ put: '<p>Closed on Monday</p>', where: 'before', of: 'e1' }] })
  assert.deepEqual(keys(asked), ['e1'])
  assert.ok(followed.length > 0)
  assert.deepEqual(unasked, [])
})
