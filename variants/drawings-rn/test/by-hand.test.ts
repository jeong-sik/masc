import assert from 'node:assert/strict'
import { test } from 'node:test'
import { elements } from '../src/nodes.ts'
import type { Given, MeasuredElement, SheetEdit, Taken } from '../src/protocol.ts'
import { drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 120_000 }

/** Facts of a drawing at 390, as far as a change by hand asks for them. */
const facts = (all: Readonly<Record<string, { readonly tag: string; readonly display?: string; readonly takes?: Readonly<Record<string, string>> }>>) => JSON.stringify({
  frame: '390', names: { ink: { kind: 'colour', is: '#222222', needs: [], text: '#222' }, 'text.gap': { kind: 'number', is: '16px', needs: [], text: '16px', facet: 'space' } },
  nodes: Object.entries(all).map(([mark, { tag }]) => ({ mark, tag, x: 0, y: 0, w: 10, h: 10, words: '' })),
  worn: { rules: [], looks: Object.fromEntries(Object.entries(all).map(([mark, { takes = {} }], dress) => [mark, { dress, takes }])), dresses: Object.values(all).map(({ display }) => ({ style: display ? { display } : {}, rules: [] })) },
})

test('what a person gives leaves every letter of the author, and is said once however often it is given', async t => {
  const { told, hello, kept, drawn } = await start(t)
  await hello()
  const page = '<!doctype html>\n<html><head><meta charset="utf-8"></head><body>\n<h1 style="color:red">느린빵</h1>\n<p>하루 60개</p></body></html>', shared = { ask: 'edit', sheet: await kept.put(page), parts: [] } as const
  const seen = await drawn.put(facts({ e1: { tag: 'h1' }, e2: { tag: 'p' } })), by = (give: Given, of: string): SheetEdit => ({ give, of, facts: seen }), first = { moved: { x: 4, y: 0 }, opacity: 0.5 }, second = { radius: 8 }
  const once = await told({ ...shared, edits: [by(first, 'e1'), by(second, 'e2')] })
  const often = await told({ ...shared, edits: [by({ moved: { x: 90, y: 9 } }, 'e1'), by({ radius: 2 }, 'e2'), by({ opacity: 0 }, 'e1'), by(first, 'e1'), by(second, 'e2')] })
  assert.equal(once.sheet.replace(/<style data-by-hand>[^]*?<\/style>/, '').replace(/ data-by-hand="[^"]*"/g, ''), page)
  assert.equal(often.sheet, once.sheet)
  assert.deepEqual([once.marks, once.edited], [[['e1', 'e1'], ['e2', 'e2']], ['<style>', 'e1', 'e2']])
})

test('what was given to an element that is gone comes to no other one', async t => {
  const { told, hello, kept, drawn } = await start(t)
  await hello()
  const facts_ = await drawn.put(facts({ e1: { tag: 'h1' }, e2: { tag: 'p' } })), sheet = await kept.put('<h1>느린빵</h1>\n<p>하루 60개</p>')
  const made = await told({ ask: 'edit', sheet, parts: [], edits: [{ give: { radius: 9 }, of: 'e2', facts: facts_ }, { remove: 'e2' }, { give: { opacity: 0.5 }, of: 'e1', facts: facts_ }] })
  assert.match(made.sheet, /opacity/)
  assert.doesNotMatch(made.sheet, /border-radius/)
})

test('what cannot be given is refused, and nothing is changed', async t => {
  const { ask, hello, kept, drawn } = await start(t)
  await hello()
  const sheet = await kept.put('<h1>느린 <b>빵</b></h1>'), seen = await drawn.put(facts({ e1: { tag: 'h1' }, e2: { tag: 'b', display: 'inline' } })), by = (give: Given, of: string): SheetEdit => ({ give, of, facts: seen })
  const whyNot = async (edit: SheetEdit) => { const answer = await ask({ ask: 'edit', sheet, parts: [], edits: [edit] }); return 'no' in answer ? answer.no.why : 'made' }
  const refused: readonly SheetEdit[] = [
    // A line of words gives nobody a width, and what sets nothing beside each other has no gap.
    by({ width: 40 }, 'e2'), by({ gap: 4 }, 'e1'),
    // Of a foundation only a colour is a colour, and only a size of letters is one.
    by({ ink: 'text.gap' }, 'e1'), by({ ground: 'red' }, 'e1'), by({ size: 'ink' }, 'e1'),
    // Only a part stands at several places.
    { give: { opacity: 1 }, of: 'e1', facts: seen, every: true }, by({ opacity: 1 }, 'e9'),
  ]
  for (const edit of refused) assert.equal(await whyNot(edit), 'not_applied', JSON.stringify(edit))
  // Send an incomplete edit to exercise the server's wire validation.
  const withoutFacts = { give: { opacity: 1 }, of: 'e1' } as SheetEdit
  for (const edit of [by({}, 'e1'), by({ opacity: 2 }, 'e1'), { ...by({ opacity: 1 }, 'e1'), only: {} }, withoutFacts]) assert.equal(await whyNot(edit), 'bad_question', JSON.stringify(edit))
  assert.equal(await whyNot(by({ opacity: 1 }, 'e1')), 'made')
})

const PAGE = `<!doctype html>
<html lang="ko"><head><style>
  @layer theme { .late { height: 30px !important } }
  .main { width: 300px }
  .title { font-size: 24px }
  .row { display: flex; column-gap: 8px }
  .row > div { height: 40px }
  .grows { flex: 1 }
  .firm { width: 60px !important; background: #eee !important }
  .column { display: flex; flex-direction: column; row-gap: 6px; height: 120px }
  .narrow { align-self: center }
  .grid { display: grid; grid-template-columns: 1fr 1fr; column-gap: 10px }
  .thin { max-width: 80px }
  .pinned { position: absolute; left: 10px; top: 700px; width: 50%; translate: 5px 5px }
</style></head><body><main class="main">
<h1 class="title">느린빵</h1>
<p class="line">하루 <b class="word">육십</b>개만 굽습니다.</p>
<div class="row"><div class="grows">하나</div><div class="firm" style="background: #fff">둘</div><div class="plain">셋</div></div>
<div class="column"><div class="tall">넷</div><div class="narrow">다섯</div></div>
<div class="grid"><div class="cell">여섯</div><div class="other">일곱</div></div>
<div class="late">여덟</div>
<div class="thin">아홉</div>
<div class="pinned">열</div>
</main></body></html>`
/** Every element of this page has a class of its own. */
const markOf = (name: string) => elements(PAGE).find(e => PAGE.slice(e.from, PAGE.indexOf('>', e.from)).includes(`class="${name}"`))!.mark
const finder = (all: readonly MeasuredElement[]) => (name: string): MeasuredElement => all.find(({ mark }) => mark === markOf(name)) ?? assert.fail(`${name} is not there`)
const near = (is: number, wanted: number, what: string) => { assert.ok(Math.abs(is - wanted) < 0.3, `${what} is ${is}, and not ${wanted}`) }

test('an element comes out as a person gave it, whatever its author wrote', PATIENT, async t => {
  const { told, hello, draft, drawn } = await start(t)
  await hello()
  const foundation = await told({ ask: 'read', text: 'foundation a\ncolour\n  ink = #222222\n  crust = #8a4b1f\n  loaf = #8a4b1f\nscale\n  title.size = 31px' })
  const page = { ...await draft(PAGE), foundation, order: ['ink', 'crust', 'loaf', 'title.size'] }, look = async (draft: typeof page) => (await told({ ask: 'draw', draft, frames: ['390'], brief: '' })).frames[0]!.facts
  const seen = await look(page), { elements: all, colours, sizes } = await told({ ask: 'measured', facts: seen }), before = finder(all)
  assert.deepEqual([colours.map(c => c.name), sizes], [['ink', 'crust', 'loaf'], [{ name: 'title.size', px: 31 }]])
  const taken: Readonly<Record<string, readonly [Taken | undefined, Taken | undefined]>> = {
    main: ['fixed', 'hug'], title: ['fill', 'hug'], word: [undefined, undefined], grows: ['fill', 'fixed'], firm: ['fixed', 'fixed'], plain: ['hug', 'fixed'],
    tall: ['fill', 'hug'], narrow: ['hug', 'hug'], cell: ['fill', 'fill'], late: ['fill', 'fixed'], pinned: ['share', 'hug'],
  }
  for (const [name, sides] of Object.entries(taken)) assert.deepEqual([before(name).room?.width, before(name).room?.height], sides, name)

  const given: Readonly<Record<string, Given>> = {
    title: { moved: { x: 12, y: -4 } }, word: { moved: { x: 3, y: 2 }, ink: '#aa0000' }, pinned: { moved: { x: 7, y: 9 } },
    row: { gap: 20, radius: 6, opacity: 0.5 }, grows: { width: 'hug' }, firm: { width: 'fill', ground: 'crust' }, plain: { width: 72, pads: [2, 10, 4, 12] },
    tall: { height: 'fill', width: 90 }, narrow: { width: 'fill', align: 'end' }, cell: { width: 44, height: 20 }, other: { width: 'hug' }, late: { height: 50 }, thin: { width: 120 },
  }
  const edits = Object.entries(given).map(([name, give]): SheetEdit => ({ give, of: markOf(name), facts: seen })), tried = await told({ ask: 'try', draft: page, frame: '390', facts: seen, edits }), after = finder(tried.elements)
  for (const [name, { moved, width, height, ...others }] of Object.entries(given)) {
    const was = before(name), is = after(name)
    if (moved) { near(is.x, was.x + moved.x, `x of ${name}`); near(is.y, was.y + moved.y, `y of ${name}`) }
    for (const [side, to] of [['width', width], ['height', height]] as const) {
      if (typeof to === 'number') near(is[side], to, `${side} of ${name}`)
      if (to !== undefined) assert.equal(is.room?.[side], typeof to === 'number' ? 'fixed' : to, `${side} of ${name}`)
    }
    for (const [what, is_] of [['pads', is.room?.pads], ['radius', is.room?.radius], ['opacity', is.room?.opacity], ['gap', is.room?.sets?.gap], ['align', is.font?.align]] as const) if (others[what] !== undefined) assert.deepEqual(is_, others[what], `${what} of ${name}`)
  }
  // Nothing goes out of the way of what was moved, and what is left of a row is taken by whoever fills it.
  near(after('line').y, before('line').y, 'y of the next line')
  const [row, grows, firm, plain, column, tall, narrow] = ['row', 'grows', 'firm', 'plain', 'column', 'tall', 'narrow'].map(after) as [MeasuredElement, MeasuredElement, MeasuredElement, MeasuredElement, MeasuredElement, MeasuredElement, MeasuredElement]
  near(grows.width + firm.width + plain.width + 40, row.width, 'the row')
  near(tall.height + narrow.height + 6, column.height, 'the column')
  assert.ok(grows.width < before('grows').width && after('other').width < before('other').width)
  // Two names have this colour, and the one that was given is told.
  assert.deepEqual([firm.fill, firm.ground, after('word').font?.ink], ['#8a4b1f', 'crust', '#aa0000'])

  // What was tried is what comes of it.
  const made = await told({ ask: 'edit', sheet: page.sheet, parts: [], edits })
  const savedSheet = (await draft(made.sheet)).sheet
  assert.deepEqual((await told({ ask: 'measured', facts: await look({ ...page, sheet: savedSheet }) })).elements, tried.elements)
  assert.ok(await drawn.get(tried.picture))

  // An element keeps its mark while something is tried, also behind something new.
  const behind = finder((await told({ ask: 'try', draft: page, frame: '390', facts: seen, edits: [{ put: '<p>오늘은 쉽니다</p>', where: 'before', of: markOf('title') }, { give: { size: 'title.size' }, of: markOf('title'), facts: seen }] })).elements)('title')
  assert.deepEqual([behind.label, behind.font?.size, behind.font?.named?.size], ['느린빵', 31, 'title.size'])
  assert.ok(behind.y > before('title').y)
})

test('a part is given something at one of its places or at all of them, and a page on some screens', PATIENT, async t => {
  const { told, hello, kept, draft } = await start(t)
  await hello()
  const page = { ...await draft('<main><day-card day="목"></day-card>\n<day-card day="금"></day-card></main>'), parts: [{ name: 'day-card', text: await kept.put('<!-- 하루 -->\n<bread-box><h2>{day}</h2></bread-box>') }, { name: 'bread-box', text: await kept.put('<article style="padding: 4px"><slot></slot></article>') }] }
  const look = async (draft: typeof page) => {
    const { frames } = await told({ ask: 'draw', draft, frames: ['390', '1440'], brief: '' })
    return Promise.all(frames.map(async ({ facts }) => { const { elements } = await told({ ask: 'measured', facts }); return { facts, of: (mark: string) => elements.find(e => e.mark === mark) ?? assert.fail(`${mark} is not there`) } }))
  }
  const [phone] = await look(page), all = (n: number) => [n, n, n, n] as const
  const { facts } = phone!, { sheet, parts } = await told({ ask: 'edit', sheet: page.sheet, parts: page.parts, edits: [
    { give: { pads: all(10), radius: 3 }, of: 'e2', facts, every: true }, { give: { pads: all(30) }, of: 'e2', facts }, { give: { opacity: 0.5 }, of: 'e3', facts, only: { from: 1440 } }, { give: { weight: 700 }, of: 'e3/e2', facts },
  ] })
  const after = await look({ ...page, sheet: await kept.put(sheet), parts: await Promise.all(parts.map(async ({ name, text }) => ({ name, text: await kept.put(text) }))) })
  for (const { of } of after) {
    // What is given to one place has a say over what the part has everywhere.
    assert.deepEqual([of('e2').room?.pads, of('e3').room?.pads], [all(30), all(10)])
    assert.deepEqual([of('e2').room?.radius, of('e3').room?.radius], [3, 3])
    // What lies in a part is the same at each of its places.
    assert.deepEqual([of('e2/e2').font?.weight, of('e3/e2').font?.weight], [700, 700])
  }
  assert.deepEqual(after.map(({ of }) => [of('e2').room?.opacity, of('e3').room?.opacity]), [[undefined, undefined], [undefined, 0.5]])
})

test('a copy of what a person changed goes its own way from the next change on', PATIENT, async t => {
  const { told, hello, kept, draft } = await start(t)
  await hello()
  /** A page and its parts as they are written. */
  interface Page { readonly sheet: string; readonly parts: readonly { readonly name: string; readonly text: string }[] }
  const held = async ({ sheet, parts }: Page) => ({ ...await draft(sheet), parts: await Promise.all(parts.map(async ({ name, text }) => ({ name, text: await kept.put(text) }))) })
  const seen = async (page: Page) => {
    const { facts } = (await told({ ask: 'draw', draft: await held(page), frames: ['390'], brief: '' })).frames[0]!, { elements } = await told({ ask: 'measured', facts })
    return { facts, of: (mark: string) => { const { opacity, radius } = elements.find(e => e.mark === mark)?.room ?? assert.fail(`${mark} is not there`); return [opacity, radius] } }
  }
  const changed = async (page: Page, of: string, give: Given, more: { readonly every?: true } = {}): Promise<Page> => {
    const { facts } = await seen(page), { sheet, parts } = await held(page)
    return told({ ask: 'edit', sheet, parts, edits: [{ give, of, facts, ...more }] })
  }

  const line = await changed({ sheet: '<main><p>하나</p></main>', parts: [] }, 'e2', { opacity: 0.5, radius: 4 }), p = /<p [^]*<\/p>/.exec(line.sheet)![0]
  const twice = await seen(await changed(await changed({ ...line, sheet: line.sheet.replace(p, `${p}\n${p}`) }, 'e3', { opacity: 0.8 }), 'e2', { radius: 9 }))
  assert.deepEqual([twice.of('e2'), twice.of('e3')], [[0.5, 9], [0.8, 4]])
  // It became a part, and what a person gives to another element takes nothing from it.
  const apart = await seen(await changed({ sheet: line.sheet.replace(p, '<one-line></one-line>\n<p>둘</p>'), parts: [{ name: 'one-line', text: p }] }, 'e3', { radius: 2 }))
  assert.deepEqual([apart.of('e2'), apart.of('e3')], [[0.5, 4], [undefined, 2]])

  // A part began as a copy of another one, and stands before it. Either can be changed first.
  const day = await changed({ sheet: '<main><day-card day="목"></day-card></main>', parts: [{ name: 'day-card', text: '<article><h2>{day}</h2></article>' }] }, 'e2', { opacity: 0.5, radius: 6 }, { every: true })
  const wide = { sheet: day.sheet.replace('<day-card', '<wide-card day="금"></wide-card>\n<day-card'), parts: [...day.parts, { name: 'wide-card', text: day.parts[0]!.text }] }
  for (const [mark, looks] of [['e2', [[0.2, 6], [0.5, 6]]], ['e3', [[0.5, 6], [0.2, 6]]]] as const) {
    const { of } = await seen(await changed(wide, mark, { opacity: 0.2 }, { every: true }))
    assert.deepEqual([of('e2'), of('e3')], looks)
  }
  // And then the other one, whose first rules the text of the copy still has.
  for (const [first, then, looks] of [['e2', 'e3', [[0.2, 6], [0.9, 6]]], ['e3', 'e2', [[0.9, 6], [0.2, 6]]]] as const) {
    const { of } = await seen(await changed(await changed(wide, first, { opacity: 0.2 }, { every: true }), then, { opacity: 0.9 }, { every: true }))
    assert.deepEqual([of('e2'), of('e3')], looks)
  }
  // A Keeper wrote the first part anew. What the copy still says of it is for nobody.
  const copy = await changed(wide, 'e2', { opacity: 0.2 }, { every: true }), anew = { ...copy, parts: copy.parts.map(part => (part.name === 'day-card' ? { ...part, text: '<article><h2>{day}</h2></article>' } : part)) }
  const { of } = await seen(await changed(anew, 'e3', { radius: 2 }, { every: true }))
  assert.deepEqual([of('e2'), of('e3')], [[0.2, 6], [undefined, 2]])
})
