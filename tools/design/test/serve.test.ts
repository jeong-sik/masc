import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { fileURLToPath } from 'node:url'
import { PROTOCOL } from '../src/protocol.ts'
import { drawing, start } from './program.ts'

const PAGE = '<style>main{padding:24px}h1{font-size:40px;color:#264}</style><main><h1>느린빵</h1><day-card day="목">60개</day-card></main>'
const CARD = '<article><h2>{day}</h2><slot></slot><a href="#">예약하기</a></article>'
const marks = (html: string) => [...html.matchAll(/data-design-/g)].length

test('every line is answered, also one that asks nothing', async t => {
  const { ask, write, strays, told, hello } = await start(t)
  assert.deepEqual(await ask({ ask: 'frames', frames: ['390'] }), { id: 1, no: { why: 'bad_question', say: ['say hello first'] } })
  const other = await ask({ ask: 'hello', protocol: PROTOCOL + 1, kept: '/', drawn: '/', fonts: '/' })
  assert.ok('no' in other && other.no.why === 'bad_question')
  await hello()
  write('not json\n[1]\n{"id":901,"ask":"paint"}\n{"id":902,"ask":"draw","draft":{}}\n')
  assert.deepEqual((await told({ ask: 'frames', frames: ['390', ' og ', 'menu 390 dark'] })).frames, [{ name: '390', size: '390' }, { name: '1200x630', size: '1200x630' }, { name: 'menu 390 dark', size: '390 dark' }])
  assert.deepEqual(strays.map(a => [a.id, 'no' in a && a.no.why]), [[0, 'bad_question'], [0, 'bad_question'], [901, 'bad_question'], [902, 'bad_question']])
  // Some programs end a line at U+2028. In JSON it is a letter like any other.
  assert.equal((await told({ ask: 'read', text: 'foundation a\ncolour\n  ink = #222222 because 앞\u2028뒤' })).lines.length, 1)
})

test('an element is read where it was written, in the page or in the part that draws it', async t => {
  const { ask, told, hello, kept } = await start(t)
  await hello()
  const sheet = await kept.put(PAGE), parts = [{ name: 'day-card', text: await kept.put(CARD) }]
  assert.deepEqual(await told({ ask: 'element', sheet, parts, mark: 'e3' }), { text: '<day-card day="목">60개</day-card>' })
  assert.deepEqual(await told({ ask: 'element', sheet, parts, mark: 'e3/e2' }), { text: '<h2>{day}</h2>', in: 'day-card' })
  for (const mark of ['e9', 'e3/e9', 'e2/e1', '']) { const none = await ask({ ask: 'element', sheet, parts, mark }); assert.ok('no' in none && none.no.why === 'no_place', mark) }
  const menu = '<main data-page="menu"><p>차림</p></main>', several = { ask: 'element', sheet: await kept.put(`<header>빵</header><main data-page="home"></main>${menu}`), parts } as const
  assert.deepEqual([await told({ ...several, mark: 'menu' }), await told({ ...several, mark: 'menu:e2' })], [{ text: menu }, { text: '<p>차림</p>' }])
  // Whoever asks for a page that is not there hears which ones are.
  for (const mark of ['pay', 'pay:e2']) { const none = await ask({ ...several, mark }); assert.ok('no' in none && /home and menu/.test(none.no.say.join()), mark) }
})

test('pages are told by the files that they leave as', async t => {
  const { ask, told, hello, kept } = await start(t)
  await hello()
  const parts = [{ name: 'day-card', text: await kept.put(CARD) }], pages = async (html: string) => ({ ask: 'pages', sheet: await kept.put(html), parts }) as const, two = (first: string, second: string) => `<main data-page="${first}">빵</main><main data-page="${second}">차림</main>`
  assert.deepEqual((await told(await pages(two('home', 'menu')))).files, ['home.html', 'menu.html'])
  assert.deepEqual((await told(await pages(PAGE))).files, ['page.html'])
  // Nobody has written a page there yet.
  assert.deepEqual((await told(await pages(' \n'))).files, [])
  for (const html of [two('home', 'home'), two('home', 'day-card'), two('home', '2')]) { const none = await ask(await pages(html)); assert.ok('no' in none && none.no.why === 'unreadable', html) }
})

test('an answer holds no half of a letter, whatever it was cut out of', async t => {
  const { ask, hello, kept } = await start(t)
  await hello()
  // The sixtieth unit, where what a refusal repeats is cut, is the first half of the bread.
  const old = `${'가'.repeat(59)}🍞`, answer = await ask({ ask: 'edit', sheet: await kept.put(PAGE), parts: [], edits: [{ old, new: '' }] })
  assert.ok('no' in answer && answer.no.why === 'not_applied')
  assert.ok(answer.no.say.every(line => line.isWellFormed()), answer.no.say.join())
})

test('what a refused edit is told of can be sent in its place', async t => {
  const { ask, told, hello, kept } = await start(t)
  await hello()
  const rule = 'h1 {\n    color: #264;\n  }', sheet = await kept.put(`<style>\n  ${rule}\n</style>\n<h1>느린빵</h1>`)
  const answer = await ask({ ask: 'edit', sheet, parts: [], edits: [{ old: rule.replace('#264', '#246'), new: '' }] })
  assert.ok('no' in answer && answer.no.why === 'not_applied')
  const near: unknown = JSON.parse(/nearest is (".*")/.exec(answer.no.say.join())![1]!)
  assert.ok(typeof near === 'string')
  assert.equal((await told({ ask: 'edit', sheet, parts: [], edits: [{ old: near, new: '' }] })).sheet, '<style>\n  \n</style>\n<h1>느린빵</h1>')
})

test('an edit after which nobody could tell the pages apart is refused, and one that mends them is not', async t => {
  const { ask, told, hello, kept } = await start(t)
  await hello()
  const page = (name: string) => `<main data-page="${name}"><p>빵</p></main>`, put = async (html: string, more: string, where: 'after' | 'last') => ({ ask: 'edit', sheet: await kept.put(html), parts: [], edits: [{ put: more, where, of: 'menu' }] }) as const
  const clear = page('home') + page('menu'), twice = clear + page('home')
  for (const [more, where] of [[page('menu'), 'after'], [page('Menu'), 'after'], [page('done'), 'last']] as const) { const none = await ask(await put(clear, more, where)); assert.ok('no' in none && none.no.why === 'not_applied', more) }
  assert.equal((await told(await put(clear, page('done'), 'after'))).sheet, clear + page('done'))
  // Two of its pages have one name, and a third page does not make that worse.
  assert.ok((await told(await put(twice, page('done'), 'after'))).sheet.includes('done'))
})

test('without an edit the texts come back as they are, and every mark stands for itself', async t => {
  const { told, hello, kept } = await start(t)
  await hello()
  const same = await told({ ask: 'edit', sheet: await kept.put(PAGE), parts: [], edits: [] })
  assert.equal(same.sheet, PAGE)
  assert.deepEqual(same.marks, [['e1', 'e1'], ['e2', 'e2'], ['e3', 'e3']])
  assert.deepEqual(same.edited, [])
})

test('what a page asks for and does not get is told once, however it was asked for', { ...drawing, timeout: 120_000 }, async t => {
  const { told, draft, hello } = await start(t)
  await hello()
  const made = await told({ ask: 'draw', frames: ['390', '1440'], brief: '', draft: await draft(`<style>main { background: url(asset:sea.png) } p { background: url(https://bread.example/flour.png); animation: raise var(--slow) both }
    :root { --slow: 2s; --enter: drift 1s; --way: sway } main { animation: var(--enter) } a { animation-name: var(--way) } a:hover { animation: nudge 1s } day-row { animation: inherit } img { animation: bob 1s } @media print { @keyframes bob { to { scale: 0 } } }</style>
    <main><img src="asset:boat.png" alt="A boat"><img src="asset:boat.png" alt="Another"><img src="https://bread.example/crust.png" alt="A crust" style="display:block;width:200px;height:120px"><img src="빵 하나.png#top" alt="A loaf">
    <img src="asset:oven.png" style="display:none"><day-row></day-row><p>Bread</p><img src="https://bread.example/%ED%95%9C%20salt.png" alt=""><a href="#">Order</a></main>`) })
  const said = [...made.lacking, ...made.bounds.flatMap(b => b.readings.map(r => r.say))]
  for (const name of ['sea.png', 'flour.png', 'boat.png', 'crust.png', '빵 하나.png', 'oven.png', 'day-row', 'salt.png', 'raise', 'drift', 'sway', 'nudge']) assert.equal(said.join('\n').split(name).length - 1, 1, name)
  // An empty place is told with its size, also where nothing holds it open.
  for (const [name, place] of [['boat.png', /\be2\b.*\be3\b/], ['crust.png', /\be4\b.*\b200x120px/], ['salt.png', /\be9\b.*\b0x[\d.]+px/]] as const) assert.match(said.find(line => line.includes(name))!, place)
  assert.doesNotMatch(said.join('\n'), /bob|inherit|var\(/, 'these @keyframes are there, and those are no names')
})

test('parts that stand in a grid lie there side by side', { ...drawing, timeout: 120_000 }, async t => {
  const { told, draft, hello, kept, drawn } = await start(t)
  await hello()
  // A row of films, each as wide as its minutes. Put in place after the page had been laid out, each left an empty column behind it, and what was read of the page was not what the picture shows.
  const page = '<style>ol { display: grid; grid-template-columns: repeat(12, 24px) } film-seam { display: contents }</style><ol><film-seam minutes="3">Lint</film-seam> <film-seam minutes="4">Sock</film-seam> <film-seam minutes="5">Receipt</film-seam></ol>'
  const parts = [{ name: 'film-seam', text: await kept.put('<li style="grid-column: span {minutes}"><slot></slot></li>\n') }]
  const { frames: [phone] } = await told({ ask: 'draw', draft: { ...await draft(page), parts }, frames: ['390'], brief: '' })
  assert.match((await drawn.get(phone!.outline))!.toString('utf8'), /^e1 ol .* 3 side by side$/m)
})

test('the program that masc carries draws what the sources draw', { ...drawing, timeout: 300_000 }, async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-bundle-')); t.after(() => rm(folder, { recursive: true, force: true }))
  await promisify(execFile)(process.execPath, [fileURLToPath(new URL('../scripts/bundle.ts', import.meta.url)), join(folder, 'engine')])
  const [ours, carried] = await Promise.all([start(t), start(t, join(folder, 'engine', 'engine.mjs'))])
  const drawn = await Promise.all([ours, carried].map(async ({ hello, told, draft, kept, drawn }) => {
    const { engine, none } = await hello()
    assert.equal(none, undefined)
    const parts = [{ name: 'day-card', text: await kept.put(CARD) }], made = await told({ ask: 'draw', draft: { ...await draft(PAGE), parts }, frames: ['390', '1440'], brief: '' })
    assert.equal(marks((await drawn.get(made.pages[0]!.page))!.toString('utf8')), 0, 'the page that leaves carries no marks of ours')
    assert.deepEqual(made.lacking, [])
    return { engine, made }
  }))
  assert.notEqual(drawn[0]!.engine, drawn[1]!.engine)
  assert.deepEqual(drawn[1]!.made, drawn[0]!.made)
})
