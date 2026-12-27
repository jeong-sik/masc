// What an edit is answered with, from the edit to the changes in their parts, as
// the add-on asks for it.
import assert from 'node:assert/strict'
import { test, type TestContext } from 'node:test'
import { told as sorted } from '../src/difference/told.ts'
import type { Changed, Draft, SheetEdit } from '../src/protocol.ts'
import { drawing, start } from './program.ts'

/** The first of these tests draws more than fifty pictures, on machines that draw other tests beside it. */
const PATIENT = { ...drawing, timeout: 600_000 }

interface Page { readonly html: string; readonly foundation?: string; readonly parts?: Readonly<Record<string, string>> }
/** `html` is the page typed anew, and the edits are those of its parts then. `foundation` is another one. */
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
      return { changes, same, ...sorted([...names, ...(typed ? ['<page>'] : made.edited)], changes) }
    },
  }
}
const keys = (all: readonly { readonly key: string }[]) => all.map(c => c.key)

/** Nothing else was done to the page, so whatever is told has to lead back to the change. */
async function leadBack(t: TestContext, { after }: Awaited<ReturnType<typeof studio>>, changes: Readonly<Record<string, Change>>) {
  for (const [name, change] of Object.entries(changes)) await t.test(name, async () => {
    const { asked, unasked } = await after(change)
    assert.ok(asked.length > 0)
    // Two that are no longer in line are the exception, and have a test of their own.
    assert.deepEqual(unasked.filter(c => !/ (left|right|centre|top|bottom|middle|baseline)$/.test(c.key)), [])
  })
}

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
.days{--shade:#f1e4d0;display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:var(--gap)}
@container (min-width:340px){.days{padding:6px}}
h1::after{content:"";position:absolute;left:0;top:4px;width:40px;height:4px;background:var(--accent)}
.since{float:left;width:60px;height:60px;display:grid;place-items:center;background:rgba(42,26,16,.05)}
.note{color:var(--accent);background:var(--shade,#fff)} table:has(em){margin-top:20px} main:has(em) h1{color:var(--accent)}
dl{display:grid;grid-template-columns:auto 1fr;gap:var(--gap)} dl>*{display:contents}
form{display:grid;justify-items:start;gap:60px;margin-top:60px;accent-color:#2050c0} button{outline:2px solid;outline-offset:2px}
.bare{border:0;background:none} .cut{width:90px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis} .halves{width:300px;columns:2;column-rule:2px solid #b3401a}
${WIDE}
</style>
<main>
  <h1>Slow bread</h1>
  <section class="days"><day-card day="Thu">60 loaves</day-card><day-card day="Fri">80 loaves</day-card></section>
  <table><tr><td>Thu</td><td>Rye</td></tr><tr><td>Fri</td><td>Fig</td></tr></table>
  <div><aside class="since">Since 1987</aside><p class="note">Order a day before.</p></div>
  <footer><p>We bake three days a week, in an oven that a neighbour built from the bricks of an old mill. What is left on Saturday goes to the school across the street.</p></footer>
  <dl><div><dt>Rye</dt><dd>4,000</dd></div><div><dt>Oat</dt><dd>3,000</dd></div><price-row of="Fig">5,000</price-row></dl>
  <form><input type="checkbox" checked><input class="bare" value="One loaf"><button>Order</button><p class="cut">Flour, water, salt and time</p><p class="halves">Rye from the hills in the north and oats from the fields by the river</p></form>
</main>`
const CARD = '<style>.card{border:1px solid var(--ink);padding:var(--gap)}</style><article class="card"><day-name of="{day}"></day-name> <slot></slot></article>'
const PARTS = { 'day-card': CARD, 'day-name': '<b>{of}</b>', 'price-row': '<div><dt>{of}</dt><dd><slot></slot></dd></div>' }

test('whatever comes of a change leads back to it', PATIENT, async t => {
  await leadBack(t, await studio(t, { html: BREAD, foundation: VALUES, parts: PARTS }, ['390', '1200']), {
    'a name that another is made of': { foundation: VALUES.replace('gap = 8px', 'gap = 14px') },
    // It leaves less room to what is measured by it, and no room for two cards beside each other.
    'a rule of the sheet': { edits: [{ old: 'main{padding:16px', new: 'main{padding:50px' }] },
    'the styles of the page itself': { edits: [{ old: 'body{margin:0', new: 'body{margin:0;padding:12px' }] },
    'the ground of the page, which shows wherever nothing lies on it': { edits: [{ old: 'body{margin:0', new: 'body{margin:0;background:#f1e4d0' }] },
    'a rule that is for others now': { edits: [{ old: '.note{', new: 'td{' }] },
    'a rule that stands before the one that it had the last word over': { edits: [{ old: WIDE, new: '' }, { old: 'body{', new: `${WIDE} body{` }] },
    'a margin that reaches out of what holds it': { edits: [{ old: '.note{', new: '.note{margin-bottom:40px;' }] },
    'room beside words that nobody sees a box around': { edits: [{ old: 'h1{font-size', new: 'h1{padding-left:20px;font-size' }] },
    'words that stand at another place in their box': { edits: [{ old: 'place-items:center', new: 'place-items:start' }] },
    'something that words run around': { edits: [{ old: 'width:60px', new: 'width:160px' }] },
    // Neither the width of these words nor the size that they say they have is another.
    'a zoom of what holds some words': { edits: [{ old: 'body{', new: 'footer{zoom:1.3} body{' }] },
    // A canvas that is asked for either says the same.
    'a colour that is nearly clear': { edits: [{ old: '42,26,16,.05', new: '36,24,14,.05' }] },
    // Each stands so far from the others that one which is not read would show in the picture alone.
    'a tick, an outline, the end of a cut line and the line between two columns': { edits: [
      { old: 'accent-color:#2050c0', new: 'accent-color:#1b5e20' }, { old: 'outline-offset:2px', new: 'outline-offset:6px' },
      { old: 'text-overflow:ellipsis', new: 'text-overflow:clip' }, { old: '2px solid #b3401a', new: '2px solid #2050c0' },
    ] },
    'what the styles draw beside an element': { edits: [{ old: 'left:0', new: 'left:30px' }] },
    'a longer title': { edits: [{ in: 'e2', old: 'Slow bread', new: 'Bread that rises slowly for two whole days' }] },
    'an element that is new': { edits: [{ put: '<p>Closed on Monday</p>', where: 'before', of: 'e3' }] },
    'one that is gone': { edits: [{ remove: 'e2' }] },
    'one that was moved': { edits: [{ move: 'e13', where: 'before', of: 'e2' }] },
    'one that holds now what held it': { edits: [{ move: 'e14', where: 'before', of: 'e13' }, { move: 'e13', where: 'last', of: 'e14' }] },
    'a cell of a table whose tbody nobody wrote': { edits: [{ in: 'e9', old: 'Rye', new: 'Rye with a little honey' }] },
    // The ground of the note is another one, though nothing was done to the note itself or to a rule.
    'a class that sets what is used inside': { edits: [{ in: 'e13', old: '<div>', new: '<div class="days">' }] },
    'something moved into what sets what is used inside': { edits: [{ move: 'e13', where: 'last', of: 'e3' }] },
    'a property that is made of itself': { edits: [{ old: 'background:var(--shade,#fff)', new: '--shade:var(--shade);background:var(--shade,#eee)' }] },
    'an element that a rule looks for in another': { edits: [{ put: '<em>new</em>', where: 'last', of: 'e9' }] },
    // The rows of the last list hold two elements each and have no box themselves.
    'the look of what has no box': { edits: [{ old: 'dl>*{', new: 'dl>*{color:#2050c0;' }] },
    'something new that has no box': { edits: [{ put: '<div><dt>Nut</dt><dd>6,000</dd></div>', where: 'first', of: 'e18' }] },
    'something moved that has no box': { edits: [{ move: 'e25', where: 'first', of: 'e18' }] },
    'the markup of a part that has no box': { edits: [{ in: 'price-row', old: '{of}', new: '{of} from our garden' }] },
    'what a part is given and hands on': { edits: [{ in: 'e4', old: 'Thu', new: 'Thursday morning' }] },
    'the markup of a part': { edits: [{ in: 'day-card', old: '</day-name>', new: '</day-name> <em>soon</em>' }] },
    // The cards have other marks after the change than before it.
    'what a part draws no more, and something new before it': { edits: [{ in: 'day-card', old: '<day-name of="{day}"></day-name>', new: '' }, { put: '<p>Closed on Monday</p>', where: 'before', of: 'e3' }] },
    'the styles of a part': { edits: [{ in: 'day-card', old: 'padding:var(--gap)', new: 'padding:20px' }] },
    'a page typed anew': { html: BREAD.replace('<h1>Slow', '<p>Closed on Monday</p><h1>Slower') },
    'a page typed anew that comes with another part': { html: BREAD, edits: [{ in: 'day-card', old: 'padding:var(--gap)', new: 'padding:20px' }, { in: 'day-card', old: '</day-name>', new: '</day-name> <em>soon</em>' }] },
    'a page typed anew in its styles alone': { html: BREAD.replace('main{padding:16px', 'main{padding:50px') },
    'a page typed anew with its rules in another order': { html: BREAD.replace(WIDE, '').replace('body{', `${WIDE} body{`) },
  })
})

test('what the page draws around all that it holds leads back to the change, too', PATIENT, async t => {
  // Longer than the screen, which such a frame is as high as while the page itself is not placed.
  const around = (body: string, ground: string) => `<style>body{margin:0;${body}} body::before{content:"";position:absolute;inset:0;z-index:-1;${ground}} p{margin:0 0 600px}</style><main><p>Open on Thursday</p><p>Since 1987</p></main>`
  const framed = await studio(t, { html: around('', 'border:6px solid #b3401a') }, ['390']), placed: Change = { edits: [{ old: 'body{margin:0', new: 'body{margin:0;position:relative' }] }
  await leadBack(t, framed, { 'a page that is placed now, and its frame is as high as all of it': placed })
  assert.ok(keys((await framed.after(placed)).followed).includes('body look'))
  await leadBack(t, await studio(t, { html: around('position:relative', 'background:linear-gradient(#fff,#b3401a)') }, ['390']), {
    'a page that is longer now, and its gradient with it': { edits: [{ in: 'e2', old: 'Thursday', new: 'Thursday, on Friday and on Saturday until the last loaf is gone' }] },
  })
})

test('what parts make of each other leads back to whoever wrote it', PATIENT, async t => {
  // One part asks for another twice, and one is nothing but another.
  await leadBack(t, await studio(t, {
    html: '<main><h1>Bread</h1><day-list day="Thu"><p>Closed at noon</p></day-list><last-row></last-row><day-box><last-row></last-row><b slot="end">Nut</b><b slot="top">Oat</b></day-box></main>',
    parts: {
      'day-list': '<section><day-row day="{day}">Rye</day-row><day-row day="{day}"><slot>Oat</slot></day-row></section>',
      'day-row': '<div><b>{day}</b> <span><slot>Nothing</slot></span> <i>{price=free}</i></div>',
      'last-row': '<day-row day="{day=Sat}">Fig</day-row>',
      'day-box': '<section><slot></slot><slot name="end"></slot></section>',
    },
  }, ['390']), {
    'what the page gives a part, which hands it on': { edits: [{ in: 'e3', old: 'Thu', new: 'Fri' }] },
    'nothing given any more, so that a part shows its own words': { edits: [{ remove: 'e4' }] },
    'something given that stands beside the part now': { edits: [{ move: 'e4', where: 'before', of: 'e3' }] },
    'what one part gives another': { edits: [{ in: 'day-list', old: 'Rye', new: 'Fig' }] },
    'a slot that is gone': { edits: [{ in: 'day-row', old: '<slot>Nothing</slot>', new: '' }] },
    'a slot that is gone, for which a part was given': { edits: [{ in: 'day-box', old: '<slot></slot>', new: '' }] },
    'a part that stands now where there is no slot for it': { edits: [{ move: 'e3', where: 'last', of: 'e5' }] },
    'what is given by a part that is nothing but another one': { edits: [{ in: 'last-row', old: 'Fig', new: 'Plum' }] },
    'what the page gives that one': { edits: [{ in: 'e5', old: '<last-row>', new: '<last-row day="Sun">' }] },
    'what that one says while nothing is given': { edits: [{ in: 'last-row', old: 'Sat', new: 'Sun' }] },
    'another part in the place of one': { edits: [{ old: '<day-list day="Thu"><p>Closed at noon</p></day-list>', new: '<day-row day="Thu"><p>Closed at noon</p></day-row>' }] },
    'a part in the place of an element': { edits: [{ old: '<p>Closed at noon</p>', new: '<day-row day="Mon">Closed at noon</day-row>' }] },
    'an element in the place of a part, with something in it that had no slot': { edits: [{ old: '<day-box><last-row></last-row><b slot="end">Nut</b><b slot="top">Oat</b></day-box>', new: '<div><last-row></last-row><b slot="end">Nut</b><b slot="top">Oat</b></div>' }] },
    'another part that a part asks for': { edits: [{ in: 'last-row', old: '<day-row day="{day=Sat}">Fig</day-row>', new: '<day-list day="{day=Sat}">Fig</day-list>' }] },
  })
})

const SPACES = 'foundation list\ncolour\n  line = #2a1c12\nspace\n  page = 24px\n  day = 60px\n  gap = 8px\nmotion\n  slow = 200ms'
/** Two days with their prices below each other. A part draws the second one. */
const LIST: Page = {
  foundation: SPACES,
  html: `<style>p{display:flex;margin:0}</style><main>
<p><b style="min-width:var(--day)">Thu</b><span style="margin-left:var(--gap);border:0 solid var(--line);animation:none var(--slow)">4,000</span></p>
<day-row></day-row></main>`,
  parts: { 'day-row': '<p><b style="min-width:60px">Fri</b><span style="margin-left:8px">5,000</span></p>' },
}
const PRICES = 'e4 e5/e3 left'

test('a line that broke was not asked for, unless one of its two elements was changed itself', PATIENT, async t => {
  const { after } = await studio(t, LIST, ['390'])
  // What pushes a price does not count. Neither does a rule or a part that moves it, since they reach many places.
  const pushed: readonly Change[] = [
    { edits: [{ in: 'e3', old: 'Thu', new: 'Thursday morning' }] },
    { foundation: SPACES.replace('day = 60px', 'day = 90px') },
    { edits: [{ old: 'margin:0}', new: 'margin:0} p:first-child span{position:relative;left:20px}' }] },
    { edits: [{ in: 'day-row', old: 'margin-left:8px', new: 'margin-left:30px' }] },
    // Its colour and its time are others, too, but neither moves a price.
    { foundation: SPACES.replace('#2a1c12', '#b3401a').replace('200ms', '300ms'), edits: [{ old: 'margin:0}', new: 'margin:0} p:first-child span{position:relative;left:20px}' }] },
    // The foundation has a name that is called page, which is not the page that was typed anew.
    { html: LIST.html.replace('margin:0}', 'margin:0} p:first-child span{position:relative;left:20px}') },
    // Its class is new, and does something else.
    { edits: [{ old: 'margin:0}', new: 'margin:0} .far{color:#b3401a} p:first-child span{position:relative;left:20px}' }, { in: 'e4', old: '<span', new: '<span class="far"' }] },
    // Other words in the price that stayed are no reason for the other one to leave.
    { edits: [{ old: 'margin:0}', new: 'margin:0} p:last-child span{position:relative;left:20px}' }, { in: 'e4', old: '4,000', new: '4,100' }] },
  ]
  for (const change of pushed) {
    const { followed, unasked } = await after(change)
    assert.deepEqual(keys(unasked), [PRICES])
    assert.ok(followed.some(({ say }) => /\bmoved\b/.test(say)))
  }
  const itself: readonly Change[] = [
    { foundation: SPACES.replace('gap = 8px', 'gap = 20px') }, { edits: [{ in: 'e4', old: 'var(--gap)', new: '30px' }] },
    { edits: [{ old: 'margin:0}', new: 'margin:0} .far{position:relative;left:20px}' }, { in: 'e4', old: '<span', new: '<span class="far"' }] },
  ]
  for (const change of itself) {
    const { followed, unasked } = await after(change)
    assert.deepEqual(unasked, [])
    assert.ok(keys(followed).includes(PRICES))
  }
  assert.deepEqual((await after({ edits: [{ move: 'e4', where: 'before', of: 'e3' }] })).unasked, [])

  // Here a text begins with a word that was given the class, so the edge of the text is where that word stands.
  const texts = await studio(t, { html: '<style>body{margin:20px} p{margin:0}</style><main><p><cite>Rye</cite> is back</p><p>Open on Thursday</p></main>' }, ['390'])
  const lost = async (rules: string) => keys((await texts.after({ edits: [{ old: 'p{margin:0}', new: `p{margin:0} ${rules}` }, { in: 'e3', old: '<cite', new: '<cite class="out"' }] })).unasked)
  assert.deepEqual(await lost('.out{margin-left:-8px}'), [])
  assert.deepEqual(await lost('.out{color:#b3401a} p:first-child{margin-left:-8px}'), ['e2 e4 left'])

  // Whoever asks for another part asks for all that it does to what it is given, but not for what else pushes the words beside that.
  const card = (part: string, words: string) => `<${part}><p>${words}</p></${part}>`, rye = card('day-card', 'Rye')
  const cards = await studio(t, {
    html: `<style>p{margin:0}</style><main>${rye}${card('day-card', 'Fig')}${card('day-card', 'Oat and honey')}</main>`,
    parts: { 'day-card': '<section style="padding:16px"><slot></slot></section>', 'day-row': '<div><slot></slot></div>' },
  }, ['390'])
  const unasked = async (now: string, css = '') => keys((await cards.after({ edits: [{ old: rye, new: now }, { old: 'p{margin:0}', new: `p{margin:0} ${css}` }] })).unasked)
  for (const now of [card('day-row', 'Rye'), '<div><p>Rye</p></div>']) {
    assert.deepEqual(await unasked(now), [], now)
    assert.deepEqual([...new Set((await unasked(now, 'main>:nth-child(2) p{margin-left:20px}')).map(key => key.includes('e5')))], [true], now)
  }
})

test('a line went with the declaration that kept it, unless something else would have broken it all the same', PATIENT, async t => {
  // The button sits in the middle of its row, the second card beside the first, and the second box at the top of its cell.
  const html = `<style>body{margin:0} p{margin:0;font-size:40px;line-height:40px} button{padding:0;height:60px} .row{display:grid;grid-template-columns:200px 100px;align-items:center}
.days{display:grid;grid-template-columns:100px 100px} .day{height:40px;border:1px solid} table{border-spacing:0} td{padding:0;height:90px;vertical-align:top} i{display:block;height:20px;border:1px solid} .tall{height:50px}</style>
<main><div class="row"><p>14</p><button>Order</button></div><div class="days"><div class="day">Rye</div><div class="day">Fig</div></div><table><tr><td><i></i></td><td><i class="tall"></i></td></tr></table></main>`
  const { after } = await studio(t, { html }, ['390'])
  const row = { old: 'align-items:center', new: 'align-items:start' }, days = (columns: string) => ({ old: 'columns:100px 100px', new: `columns:${columns}` }), cells = { old: 'vertical-align:top', new: 'vertical-align:bottom' }
  const lines = async (edits: readonly SheetEdit[]) => { const { followed, unasked } = await after({ edits }); return [followed, unasked].map(all => keys(all).filter(key => / (left|top|middle)$/.test(key)).map(key => key.split(' ').at(-1))) }
  for (const [edit, side] of [[row, 'middle'], [days('100px'), 'top'], [cells, 'top']] as const) assert.deepEqual(await lines([edit]), [[side], []], edit.new)
  // A margin moves the button besides, and a new day takes the place of the first one.
  assert.deepEqual(await lines([row, { old: 'button{', new: 'button{margin-top:30px;' }]), [[], ['middle']])
  const [followed, unasked = []] = await lines([days('120px 100px'), { put: '<div class="day">Nut</div>', where: 'before', of: 'e6' }])
  assert.deepEqual([followed, unasked.includes('top')], [[], true])
})

test('a move leads back to whoever was moved, also where another one seems to have moved instead', PATIENT, async t => {
  // Less stands in the line that the two sections pass than in the sections.
  const html = '<main><section><h2>Rye</h2><p>Dark</p></section><section><h2>Fig</h2><p>Sweet</p></section><p>Open on Thursday</p><footer>Since 1987</footer></main>'
  const { changes, unasked } = await (await studio(t, { html }, ['390'])).after({ edits: [{ move: 'e2', where: 'before', of: 'e9' }, { move: 'e5', where: 'before', of: 'e9' }] })
  assert.ok(changes.length > 0)
  assert.deepEqual(unasked, [])
})

test('what goes into a part, or out of it, leads back to whoever was moved', PATIENT, async t => {
  // No element of this part is around its slot, so what is given to it stands beside the title, as it does without the part.
  await leadBack(t, await studio(t, {
    html: '<main><day-lines day="Thu"><p>Rye</p></day-lines><h1>Bread</h1><p>Closed on Monday</p></main>',
    parts: { 'day-lines': '<h2>{day}</h2><slot></slot><p>Until noon</p>' },
  }, ['390']), {
    'into it, past the title': { edits: [{ move: 'e5', where: 'after', of: 'e3' }] },
    'out of it, right after it': { edits: [{ move: 'e3', where: 'after', of: 'e2' }] },
    'an element put around what is given to it': { edits: [{ old: '<p>Rye</p>', new: '<div><p>Rye</p></div>' }] },
    'a part put around what stays where it is': { edits: [{ old: '<p>Closed on Monday</p>', new: '<day-lines day="Mon"><p>Closed on Monday</p></day-lines>' }] },
  })
})

test('two drawings of a page are the same, and what looks otherwise without a reason is told', PATIENT, async t => {
  const { after } = await studio(t, LIST, ['390']), again = await after({})
  assert.deepEqual(again.changes, [])
  assert.ok(again.same.length > 0)
  // Nothing reads the first letter of an element on its own. That the page is laid out otherwise is no reason for it.
  for (const page of ['', 'body{position:relative}']) {
    const { asked, unasked } = await after({ edits: [{ old: 'margin:0}', new: `margin:0} ${page} span::first-letter{color:#f00}` }] })
    // Each rule that was written is told on its own.
    assert.deepEqual([...new Set(keys(asked))], ['<style>'])
    assert.ok(unasked.length > 0)
    for (const { key } of unasked) assert.match(key, / pixels$/)
  }
})

test('what is written once and shown elsewhere by its id leads back to whoever changed it', PATIENT, async t => {
  // The fourth drawing shows a gradient that is made of another one, and the last one draws beside its own box.
  const html = `<style>.off{display:none} svg{width:60px;height:60px} h1{color:#2a1c12} .crust{stroke:#b3401a} .soft{filter:url(#soft)} .far{margin-top:200px} .wide{overflow:visible}</style>
<svg class="off"><defs>
  <symbol id="one" viewBox="0 0 60 60"><path class="crust" stroke-width="6" d="M10 30h40"/></symbol>
  <symbol id="ten"><use href="#one"/><circle cx="30" cy="30" r="8" fill="currentColor"/></symbol>
  <symbol id="other" viewBox="0 0 60 60"><path stroke="#2a1c12" stroke-width="6" d="M30 10v40"/></symbol>
  <linearGradient id="low"><stop stop-color="#b3401a"/><stop offset="1" stop-color="#2a1c12"/></linearGradient><linearGradient id="high" href="#low" gradientTransform="rotate(90)"/>
  <filter id="soft"><feGaussianBlur stdDeviation="2"/></filter>
</defs></svg>
<main><h1><svg><use href="#ten"/></svg></h1><svg><use href="#one"/></svg><svg><use href="#other"/></svg><svg><rect width="60" height="60" fill="url(#high)"/></svg>
<p class="soft">Rye</p><p class="far"><svg class="wide"><use href="#one" x="60"/></svg></p><p class="far">Fig</p></main>`
  const { after } = await studio(t, { html }, ['390']), ones = ['e10', 'e4', 'e5', 'e9']
  const marks = (all: readonly Changed[]) => [...new Set(all.flatMap(({ say }) => say.match(/\be\d+\b/g) ?? []))].sort()
  for (const [old, now, by, shown] of [
    ['h40', 'h20', 'e1', ones], ['.crust{stroke:#b3401a', '.crust{stroke:#2050c0', '<style>', ones], ['h1{color:#2a1c12', 'h1{color:#2050c0', '<style>', ['e4']],
    ['stop stop-color="#b3401a"', 'stop stop-color="#f1e4d0"', 'e1', ['e7']], ['Deviation="2"', 'Deviation="4"', 'e1', ['e8']],
  ] as const) {
    const { asked, followed, unasked } = await after({ edits: [{ old, new: now }] })
    assert.deepEqual([keys(asked), marks(followed), keys(unasked)], [[by], shown, []], `${old} → ${now}`)
  }
  const typed = await after({ html: html.replace('h40', 'h20') })
  assert.deepEqual([marks(typed.followed), keys(typed.unasked)], [ones, []])
  // What looks otherwise beside them for no reason that is read is not told as theirs.
  const both = await after({ edits: [{ old: 'h40', new: 'h20' }, { old: '.soft{', new: '.far::first-letter{color:#f00} .soft{' }] })
  assert.deepEqual([marks(both.followed), keys(both.unasked)], [ones, ['e11 pixels']])
})

test('other strokes of a drawing are told once, unless something else paints them otherwise, too', PATIENT, async t => {
  const html = '<style>svg{width:80px;color:#b3401a}</style><main><svg viewBox="0 0 40 40"><circle cx="20" cy="20" r="12" fill="none" stroke="currentColor" stroke-width="2"/><text y="8" font-size="8">Rye</text></svg></main>'
  const { after } = await studio(t, { html }, ['390']), wider = { in: 'e2', old: 'stroke-width="2"', new: 'stroke-width="6"' }
  // A second label is no second line.
  for (const edit of [wider, { in: 'e2', old: '</svg>', new: '<text y="38" font-size="8">Fig</text></svg>' }]) assert.deepEqual(keys((await after({ edits: [edit] })).changes), ['e2'])
  assert.deepEqual(keys((await after({ edits: [wider, { old: '#b3401a', new: '#2050c0' }] })).changes), ['e2', '<style>', 'e2 colour'])
})

test('only what is drawn counts as gone or new in a page typed anew', PATIENT, async t => {
  // Nobody sees the second element, or the page that holds them all.
  const SHOP = '<main><p hidden>Sold out</p><h1>Slow bread</h1><p>Open on Thursday</p><aside>Since 1987</aside></main>'
  const { after } = await studio(t, { html: SHOP }, ['390'])
  /** How many are still there, of how many, and how many are new. */
  const counted = async (html: string) => (await after({ html })).asked.flatMap(c => (c.key === '<page>' ? c.say.match(/\d+/g) ?? [] : []))
  assert.deepEqual(await counted(SHOP.replace('Thursday', 'Friday')), ['4', '4', '0'])
  assert.deepEqual(await counted(SHOP.replace('<aside>Since 1987</aside>', '<nav>Rye</nav><footer>Fig</footer>')), ['3', '4', '2'])
  // With so little of it left it is another page, and nothing in that came of the change.
  const other = '<main><nav>Rye</nav><footer>Fig</footer></main>', { changes } = await after({ html: other })
  assert.deepEqual([await counted(other), keys(changes)], [['1', '4', '2'], ['<page>']])
})

test('something new that is not drawn is told, unless it is written to be out of sight', PATIENT, async t => {
  const { after } = await studio(t, { html: '<style>.note{display:none}</style><main><h1>Slow bread</h1><p>Open on Thursday</p></main>' }, ['390'])
  const asked = async (put: string) => keys((await after({ edits: [{ put, where: 'after', of: 'e2' }] })).asked)
  assert.deepEqual(await asked('<p class="note">Closed on Monday</p>'), ['e3'])
  for (const put of ['<p hidden>Closed on Monday</p>', '<dialog><p>Closed on Monday</p></dialog>']) assert.deepEqual(await asked(put), [])
})

/** The numbers in the lines of what only moved or grew. */
const steps = (all: readonly Changed[]) => all.filter(({ key }) => / (size|place)$/.test(key)).map(({ say }) => say.match(/\b\d+(?=px| elements)/g))

test('many ways to move and to grow are one line, and a few of them a line each', PATIENT, async t => {
  // One of them becomes higher, one wider, and two do both, each in a way of its own. All but the first two lie lower, and the page grows with them.
  const html = `<style>
i{display:block;width:90px;height:60px;background:#b3401a} .tall{height:var(--day)} .wide{width:var(--day)}
.flat{width:calc(var(--day)*2);height:calc(200px - var(--day))} .slim{width:calc(200px - var(--day));height:var(--day)}
</style><main><i class="tall"></i><i class="wide"></i><i class="flat"></i><i class="slim"></i><p>Rye</p></main>`
  const { after } = await studio(t, { html, foundation: SPACES }, ['390'])
  // One is twice as wide as a day.
  assert.deepEqual(steps((await after({ foundation: SPACES.replace('day = 60px', 'day = 90px') })).followed), [['6', '60']])
  // Here the first one grows with the page, and the others are pushed by it.
  const pushed = await after({ edits: [{ old: '.tall{height:var(--day)', new: '.tall{height:90px' }] })
  assert.deepEqual(steps(pushed.followed), [['2', '30'], ['4', '30']])
  /** The marks that are named when these are taken out. Those in a row are told by its ends. */
  const named = async (...gone: readonly string[]) => (await after({ edits: gone.map(remove => ({ remove })) })).asked.flatMap(({ say }) => say.match(/e\d+/g) ?? [])
  assert.deepEqual(await named('e2', 'e4', 'e6'), ['e2', 'e4', 'e6'])
  assert.deepEqual(await named('e3', 'e4', 'e5'), ['e3', 'e5'])
})

test('of several that are gone with more in them, the line says how much went with each', PATIENT, async t => {
  const html = '<main><section><h2>Rye</h2><p>Dark</p></section><section><h2>Fig</h2><p>Sweet</p></section><footer>Since 1987</footer></main>'
  const { asked } = await (await studio(t, { html }, ['390'])).after({ edits: [{ remove: 'e2' }, { remove: 'e5' }] })
  assert.deepEqual(asked.map(({ say }) => say.split(', ').at(-1)), ['with 2 elements in each'])
})

test('of a rule it is said that it changes nothing only where the pictures show that', PATIENT, async t => {
  const { after } = await studio(t, { html: '<style>.rye{cursor:help}</style><main><p class="rye">Rye</p><p>Fig</p></main>' }, ['390'])
  const isIdle = async (...edits: readonly SheetEdit[]) => (await after({ edits })).asked.filter(({ key }) => key === '<style>').map(({ say }) => say.includes('nothing'))
  assert.deepEqual(await isIdle({ old: 'help', new: 'pointer' }), [true])
  // One hides what is new. What the other does to first letters is not read, and is seen all the same.
  assert.deepEqual(await isIdle({ old: '</style>', new: '.off{display:none}</style>' }, { put: '<p class="off">Nut</p>', where: 'after', of: 'e3' }), [false])
  assert.deepEqual(await isIdle({ old: '</style>', new: '.rye::first-letter{color:#f00}</style>' }), [false])
})

test('grouping equal edits leaves the words inside the quotation alone', PATIENT, async t => {
  const html = '<main><p>Old</p><p>Old</p></main>', next = 'Box, with 2 elements in it'
  const { after } = await studio(t, { html }, ['390'])
  const { asked } = await after({ edits: ['e2', 'e3'].map(mark => ({ in: mark, old: 'Old', new: next })) })
  const together = asked.filter(({ say }) => say.includes('"Old"'))
  assert.equal(together.length, 1)
  assert.ok(together[0]!.say.includes(`"${next}"`))
  assert.deepEqual(together[0]!.say.match(/\be\d+\b/g), ['e2', 'e3'])
})

test('what came of a class for each of several elements that were given it is one line', PATIENT, async t => {
  const html = '<style>.paid{color:#b3401a}</style><main><p>Rye</p><p>Fig</p><p>Oat</p><p>Nut or plum</p></main>'
  const { after } = await studio(t, { html }, ['390'])
  assert.deepEqual(keys((await after({ edits: ['e2', 'e4'].map(mark => ({ in: mark, old: '<p', new: '<p class="paid"' })) })).followed), ['e2 colour'])
  // These two are new, and what they stand in was written otherwise as well.
  assert.deepEqual(keys((await after({ edits: ['Nut', 'plum'].map(word => ({ old: word, new: `<span class="paid">${word}</span>` })) })).followed), ['e6 colour'])
})

test('what several elements say or wear otherwise is one line, also where one of the frames does not draw them all', PATIENT, async t => {
  const html = '<style>@media (min-width:1000px){.small{display:none}}</style><main><p>Sold out</p><p>Rye</p><p>Sold out</p><p class="small">Sold out</p></main>'
  const { after } = await studio(t, { html }, ['1440', '390']), all = ['e2', 'e4', 'e5']
  const marks = (told: readonly Changed[]) => told.map(({ say }) => say.match(/\be\d+\b/g))
  assert.deepEqual(marks((await after({ edits: all.map(mark => ({ in: mark, old: 'Sold out', new: 'Back on Monday' })) })).asked), [all])
  assert.deepEqual(marks((await after({ edits: all.map(mark => ({ remove: mark })) })).asked), [all])
  assert.deepEqual(marks((await after({ edits: [{ old: '</style>', new: 'p:not(:nth-child(2)){color:#b3401a}</style>' }] })).followed), [all])
})

test('what is new is told once, also where one of the frames does not draw it', PATIENT, async t => {
  const html = '<style>@media (prefers-color-scheme:dark){.day{display:none}} @media (prefers-color-scheme:light){.night{display:none}}</style><main><p>Rye</p></main>'
  const { after } = await studio(t, { html }, ['390', '390 dark']), day = '<p class="day">Nut</p>', night = '<p class="night">Nut</p>'
  // Two of them stand below each other in one frame, and in the other case the one stands where the other one does in its own.
  for (const put of [day + day, day + night]) assert.deepEqual(keys((await after({ edits: [{ put, where: 'first', of: 'e1' }] })).asked), ['e2', 'e3'])
})

test('a removal with a different number of descendants gets its own line', PATIENT, async t => {
  const html = '<main><section><p>Rye</p></section><section><h2>Fig</h2><p>Sweet</p></section><footer>Since 1987</footer></main>'
  const { asked } = await (await studio(t, { html }, ['390'])).after({ edits: [{ remove: 'e2' }, { remove: 'e4' }] })
  assert.equal(asked.length, 2)
  const count = (mark: string) => asked.find(({ say }) => say.includes(`(${mark} before)`))?.say.split(', ').at(-1)
  assert.equal(count('e2'), 'with 1 element in it')
  assert.equal(count('e4'), 'with 2 elements in it')
})

test('of what is new it is told first how much is in it, and then where it stands in each frame', PATIENT, async t => {
  const { after } = await studio(t, { html: '<main><p>Rye</p></main>' }, ['390', '1440'])
  const { asked } = await after({ edits: [{ put: '<ul><li>Nut</li><li>Oat</li></ul>', where: 'after', of: 'e2' }] })
  assert.equal(asked.length, 1)
  assert.match(asked[0]!.say, / is new, with 2 elements in it: .+ at 390; .+ at 1440$/)
})

test('a sentence is quoted as somebody reads it, also where some of it stands in an element of its own', PATIENT, async t => {
  const long = 'Flour and water. '.repeat(13), { after } = await studio(t, { html: `<main><p>We bake <b>60 loaves</b> a day.</p><p>${long}<b>Rye</b> is back on Monday.</p><p>The first 250,000: not set yet</p></main>` }, ['390'])
  const said = async (mark: string, was: string, now: string) => (await after({ edits: [{ in: mark, old: was, new: now }] })).asked.find(({ key }) => key === mark)?.say ?? ''
  const other = await said('e2', 'a day', 'each morning'), far = await said('e4', 'Monday', 'Friday')
  assert.deepEqual(['loaves a day', 'loaves each morning'].filter(words => !other.includes(words)), [], other)
  assert.deepEqual(['Monday', 'Friday'].filter(words => !far.includes(words)), [], far)
  // What is left of a number is not another number.
  assert.deepEqual([...new Set((await said('e6', 'not set yet', 'to confirm')).match(/[\d,]+000/g))], ['250,000'])
  // Nobody reads anything else after this.
  const same = await said('e2', 'a day', '<i>a day</i>')
  assert.ok(same && !same.includes('a day'), same)
})

test('of two long texts in an attribute that place is quoted where they differ', PATIENT, async t => {
  const html = '<main><p aria-label="Loaves of bread that were sold on each day of the week: 60 on Thursday">Rye</p></main>'
  const { asked } = await (await studio(t, { html }, ['390'])).after({ edits: [{ in: 'e2', old: '60 on', new: '80 on' }] })
  assert.deepEqual(['60', '80'].filter(loaves => !asked[0]!.say.includes(loaves)), [])
})

test('words that only went into another element are not gone, and what was lost on the way there is told', PATIENT, async t => {
  const long = 'Flour, water, salt and time. '.repeat(9)
  const { after } = await studio(t, { html: `<style>h1 span{display:block} h2 b{font-size:12px;color:#888} .off{display:none}</style>
<main><h1>Slow bread</h1><h2>Since 1987</h2><p>${long}Order a day before.</p><p>60 loaves a day</p><p>Open <span>on Thursday</span></p></main>` }, ['390'])
  /** What is said of the element, and which others have other letters or colours. */
  const said = async (mark: string, old: string, now: string) => {
    const { changes } = await after({ edits: [{ in: mark, old, new: now }] })
    return [changes.find(({ key }) => key === mark)?.say ?? '', keys(changes).filter(key => / (letters|colour)$/.test(key))] as const
  }
  for (const [mark, old, now] of [
    ['e2', 'Slow bread', '<span>Slow</span><span>bread</span>'], ['e4', 'Order a day before', '<span>Order</span> a day before'],
    ['e6', '<span>on Thursday</span>', 'on Thursday'],
  ] as const) {
    const [say, others] = await said(mark, old, now)
    assert.match(say, /\bsays the same\b/)
    assert.deepEqual(others, [])
  }
  for (const [mark, old, now, words] of [
    ['e2', 'Slow bread', '', 'Slow bread'], ['e4', 'Order a day before.', '<span class="off">Order a day before.</span>', 'Order'],
    // The space between them went with the wrapping.
    ['e5', '60 loaves', '<span>60</span><span>loaves</span>', '60loaves'],
  ] as const) assert.ok((await said(mark, old, now))[0].includes(words), `${old} → ${now}`)
  // A rule that was there before takes hold of the words in their new element.
  assert.match((await said('e3', '1987', '<b>1987</b>'))[1].join(), /^e4 (letters|colour)$/)
})

test('what nothing in the styles set is told by the value that it has by itself', PATIENT, async t => {
  const { after } = await studio(t, { html: '<style>p{margin:0}</style><main><p>Open on Thursday</p></main>' }, ['390'])
  const { followed } = await after({ edits: [{ old: 'margin:0', new: 'margin:0;white-space:nowrap' }] })
  assert.match(followed.map(({ say }) => say).join(), /\bwrap → nowrap\b/)
})

test('a colour that a shadow has from the foundation is told by its name', PATIENT, async t => {
  const foundation = 'foundation list\ncolour\n  crust = oklch(0.5 0.13 40)', html = '<style>p{margin:0}</style><main><p>Open on Thursday</p></main>'
  const { followed } = await (await studio(t, { html, foundation }, ['390'])).after({ edits: [{ old: 'margin:0', new: 'margin:0;box-shadow:0 2px 4px var(--crust)' }] })
  assert.match(followed.map(({ say }) => say).join(), /\(crust\)/)
})

test('what a name does to letters and colours is told with the name, and the elements that show it', PATIENT, async t => {
  const html = '<style>h1{color:var(--line);font-size:var(--day)} p{color:#333}</style><main><h1>Slow bread</h1><p>Open on Thursday</p></main>'
  const { after } = await studio(t, { html, foundation: SPACES }, ['390']), foundation = SPACES.replace('#2a1c12', '#b3401a').replace('60px', '90px')
  const dress = (all: readonly Changed[]) => keys(all).filter(key => / (letters|colour|look)$/.test(key))
  const { asked, followed } = await after({ foundation })
  assert.deepEqual(asked.map(({ key, say }) => [key, say.match(/\be\d\b/g)]), [['line', ['e2']], ['day', ['e2']]])
  assert.deepEqual(dress(followed), [])
  // A rule that was written otherwise is a reason of its own.
  assert.deepEqual(dress((await after({ foundation, edits: [{ old: 'color:var(--line)', new: 'color:#2050c0' }] })).followed), ['e2 colour'])
})

test('what moves by less than anybody sees is not told, and what it pushes leads back to its author', PATIENT, async t => {
  // Two boxes fill their row to the pixel. With one less the second of them goes below the first.
  const html = '<style>body{margin:0} div{width:200px;font-size:0} i{display:inline-block;width:100px;height:40px;background:#b3401a}</style><main><div><i></i><i></i></div></main>'
  const { followed, unasked } = await (await studio(t, { html }, ['390'])).after({ edits: [{ old: 'width:200px', new: 'width:199px' }] })
  assert.ok(keys(followed).includes('e4 place'))
  assert.ok(followed.every(({ say }) => !say.includes('199')))
  // That the two stand beside each other no more is what nobody asked for.
  assert.deepEqual(keys(unasked), ['e3 e4 top'])
})

test('what moved leads back to what moved it, and not to words that are only written among it', PATIENT, async t => {
  const html = '<style>body{margin:0} p{margin:0;height:30px} .sub{margin-bottom:40px}</style><main><p class="sub">Open on Thursday</p><p>Rye</p><p>Can I stop?</p></main>'
  const { changes } = await (await studio(t, { html }, ['390'])).after({ edits: [{ old: 'bottom:40px', new: 'bottom:28px' }, { in: 'e4', old: ' stop', new: '' }] })
  assert.deepEqual(changes.filter(({ key }) => / place$/.test(key)).map(({ key, because }) => [key, because]), [['e3 place', ['<style>']]])
})

test('the picture is said to be the same only where most of it is', PATIENT, async t => {
  const html = '<style>body{margin:0} div{height:200px} .low{height:600px;background:#b3401a}</style><div>Rye</div><div class="low"></div>'
  const { after } = await studio(t, { html }, ['390']), same = async (edit: SheetEdit) => (await after({ edits: [edit] })).same.length
  // The words are the same in number and kind both times.
  assert.ok(await same({ old: 'background:#b3401a', new: 'background:#2050c0' }) < await same({ old: 'Rye', new: 'Fig' }))
})

test('words come in as many sizes as a promise counts', PATIENT, async t => {
  // Nobody reads an arrow as words, so it is in none of these.
  const { after } = await studio(t, { html: '<main><p>Rye</p><p>Fig <b style="font:700 40px monospace">→</b></p></main>' }, ['390'])
  const { same } = await after({ edits: [{ old: 'Rye', new: 'Oat' }] })
  assert.deepEqual(same.flatMap(say => say.match(/\d+(?= (size|weight|face))/g) ?? []), ['1', '1', '1'])
})

test('the facts of a drawing, which are kept for good, hold no picture and no style sheet', PATIENT, async t => {
  const picture = `data:image/png;base64,${'A'.repeat(5000)}needle`
  const html = `<style>/* needle */ main{background:url(${picture})}</style><main><img src="${picture}" alt="a loaf"><loaf-card photo="${picture}"></loaf-card></main>`
  const { facts } = await studio(t, { html, parts: { 'loaf-card': `<figure><img src="{photo=${picture}}" alt="a loaf"></figure>` } }, ['390'])
  for (const text of await facts()) assert.ok(!text.includes('needle'))
})

test('an answer comes also when one element holds now what held it, and has no box itself', PATIENT, async t => {
  const { after } = await studio(t, { html: '<style>section{padding:8px}</style><main><div><section><p>Rye</p></section></div></main>' }, ['390'])
  const { asked } = await after({ edits: [
    { move: 'e3', where: 'before', of: 'e2' }, { move: 'e2', where: 'last', of: 'e3' }, { old: 'padding:8px', new: 'display:contents' },
  ] })
  assert.ok(asked.length > 0)
})

// All rows before one have pushed it. An answer that follows each of them to each other one takes minutes.
test('a list of thousands is told soon after it is drawn', { ...drawing, timeout: 100_000 }, async t => {
  const rows = Array.from({ length: 3000 }, (_, i) => `<li>row ${i}</li>`).join(''), { after } = await studio(t, { html: `<main><ul>${rows}</ul></main>` }, ['390'])
  const { asked, unasked } = await after({ edits: [{ put: '<li>One more row</li>', where: 'before', of: 'e3' }] })
  assert.deepEqual([keys(asked), unasked], [['e3'], []])
})

test('a page that nests deeper than a function can call itself is told like any other', PATIENT, async t => {
  const DEEP = 3000, { after } = await studio(t, { html: `${'<div>'.repeat(DEEP)}bread${'</div>'.repeat(DEEP)}` }, ['390'])
  const { asked, followed, unasked } = await after({ edits: [{ put: '<p>Closed on Monday</p>', where: 'before', of: 'e1' }] })
  assert.deepEqual(keys(asked), ['e1'])
  assert.ok(followed.length > 0)
  assert.deepEqual(unasked, [])
})

/** On their sheet the note stands above the menus, of which there are two kinds. What a menu opens hangs below it there. */
const SET: Page = {
  foundation: SPACES,
  html: `<main><h1>Bread</h1><a-note><p>Open on Thursday</p></a-note>
<act-menu id="one">Order</act-menu><act-menu id="two" look="quiet">Later</act-menu><act-menu id="three">Fetch</act-menu></main>`,
  parts: {
    'a-note': '<style>.note{padding:var(--gap);border:1px solid var(--line)}</style><section class="note"><slot></slot></section>',
    'act-menu': `<style>.act{padding:12px 20px;color:#fff;background:#1d4ed8} .quiet{color:#1d4ed8;background:#fff} .act:hover{color:#fff;background:#1e3a8a} .list{width:160px;padding:var(--gap)}</style>
<div><button type="button" class="act {look=loud}" popovertarget="{id}"><slot></slot></button><div class="list" popover id="{id}">Rye, oat and fig</div></div>`,
  },
}
const HIGHER: Change = { edits: [{ in: 'a-note', old: 'padding:var(--gap)', new: 'padding:60px' }] }

test('whatever comes of a change on the sheet of parts leads back to it, too', PATIENT, async t => {
  const set = await studio(t, SET, ['390', 'parts']), foundation = SPACES.replace('gap = 8px', 'gap = 30px')
  await leadBack(t, set, {
    'the look of a part in one state': { edits: [{ in: 'act-menu', old: '#1e3a8a', new: '#7c2d12' }] },
    'a part that is higher': HIGHER,
    'a part that is wider than its column now': { edits: [{ in: 'act-menu', old: 'padding:12px 20px', new: 'padding:12px 120px' }] },
    'a name of the foundation': { foundation },
    'other words in a use': { edits: [{ in: 'e5', old: 'Order', new: 'Order now' }] },
    'what the page writes in a use': { edits: [{ in: 'e4', old: 'Thursday', new: 'Friday' }, { put: '<p>Closed on Monday</p>', where: 'after', of: 'e4' }] },
    'states that a part has now': { edits: [{ in: 'a-note', old: '</section>', new: '<button type="button">More</button></section>' }] },
    'a kind that is new': { edits: [{ put: '<act-menu id="four" look="wide">Now</act-menu>', where: 'before', of: 'e5' }] },
    'a kind that another use stands for now': { edits: [{ remove: 'e5' }] },
    'a new use that stands for its kind now': { edits: [{ put: '<act-menu id="four">Now</act-menu>', where: 'before', of: 'e5' }] },
    'a page typed anew': { html: SET.html.replace('Later', 'Tomorrow').replace('<h1>', '<p>Closed on Monday</p><h1>') },
  })
  // The page and the sheet both show it.
  assert.equal(keys((await set.after({ foundation })).changes).filter(key => key === 'gap').length, 1)
})

test('what was done to a part is told once for all of its states, and nothing of those that only gave way to it', PATIENT, async t => {
  const { after } = await studio(t, SET, ['parts']), { changes } = await after({ edits: [{ in: 'act-menu', old: '#1e3a8a', new: '#7c2d12' }] })
  assert.deepEqual(keys(changes), ['<act-menu>', 'act-menu/e2 colour'])
  assert.match(changes[1]!.say, /\bhover\b/)
  assert.doesNotMatch(changes[1]!.say, /\brest\b/)
  // Menus of another width are not held against those before, so nobody knows what this comes to in the picture.
  const { asked } = await after({ edits: [{ in: 'act-menu', old: 'padding:12px 20px', new: 'padding:12px 120px' }] })
  assert.deepEqual([keys(asked), asked.some(({ say }) => say.includes('nothing'))], [['<act-menu>'], false])
  // All menus lie lower, and with them what they open.
  const higher = await after(HIGHER)
  assert.deepEqual(higher.changes.filter(({ key, say }) => `${key} ${say}`.includes('act-menu')), [])
  assert.ok(higher.same.length === 1 && higher.same[0]!.includes('a-note') && !higher.same[0]!.includes('act-menu'), higher.same[0])
  // The second kind is the only one now, and goes by the number of the first.
  assert.deepEqual(keys((await after({ edits: [{ remove: 'e5' }, { remove: 'e7' }] })).changes), ['was e5'])
})
