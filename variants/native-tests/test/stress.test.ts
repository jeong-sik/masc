// What is told of a page with other content: what goes wrong only with it,
// what can hold more or nothing, and whether words say that nothing is there.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { TALLEST } from '../src/eyes/look.ts'
import type { Stress } from '../src/protocol.ts'
import type { Done, Stressed } from '../src/stress.ts'
import { type Job, openHand } from '../src/studio.ts'
import { tellStress } from '../src/tell-stress.ts'
import { decided } from './decided.ts'
import { idsIn } from './ids.ts'
import { browser as program, drawing, noFonts, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }, FRAME = { width: 600, height: 500, fixed: false, dark: false }
/** One dark point. */
const LOAF = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mNQUlICAADQAGd9VjPaAAAAAElFTkSuQmCC'

/** Five weeks: the last two days of a month, the next one, and three days more. */
const MONTH = Array.from({ length: 5 }, (_, week) => `<tr>${Array.from({ length: 7 }, (_, day) => `<td>${((week * 7 + day + 28) % 30) + 1}</td>`).join('')}</tr>`).join('')

/** Elements go by their ids here. */
interface Case {
  readonly stress: Stress
  readonly styles: string
  readonly body: string
  readonly done: readonly string[]
  /** What goes wrong only then, and where. */
  readonly flaws: readonly string[]
}
const CASES: readonly Case[] = [
  {
    // The pale words are longer too, but they were as pale before. The second name is one word now, and wider than its line. In the last text a word is broken that had room.
    stress: 'long', done: ['words 5', 'names 2', 'amounts 1'], flaws: ['clipped cut', 'cut split'],
    styles: 'li { width: 240px } #cut { height: 34px; overflow: hidden } #free { overflow-wrap: anywhere } #pale { color: #bbb } #split { width: 5.6em; font-family: monospace; word-break: break-all }',
    body: '<ul><li id="cut">Country rye</li></ul><ul><li id="free">Spelt</li></ul><p id="pale">Baked this morning</p><p><b>9,000 won</b> for a loaf</p><p id="split">Crusts</p>',
  },
  {
    stress: 'short', done: ['words 2', 'names 0', 'amounts 0'], flaws: ['control yes', 'control no'],
    styles: 'button { height: 30px; padding: 0; border: 0; background: #ddd; font-size: 12px }',
    body: '<button id="yes">Order a loaf</button> <button id="no">Cancel it</button> <p>What you order until six in the evening is baked in the night and waits at the gate.</p>',
  },
  {
    // Nobody takes the links out of a menu, or the days out of a week or a month. White letters need their photograph.
    stress: 'empty', done: ['told: told says Nothing baked today', 'said: none says Nobody has ordered', 'mute: nothing says so', 'monday: nothing says so', 'photographs 1'], flaws: ['contrast over'],
    styles: `#told:empty::after { content: "Nothing baked today" } #none { display: none } #box:not(:has(li)) #none { display: block }
      #photo { background: #fff url(${LOAF}) 0 0 / cover } #over { margin: 0; padding: 20px; color: #eee }`,
    body: `<nav><ul id="menu"><li><a href="#">Home</a></li><li><a href="#">Orders</a></li></ul></nav><ul id="told"><li>Rye</li><li>Spelt</li></ul>
      <section id="box"><ul id="said"><li>Oats</li></ul><p id="none">Nobody has ordered</p></section>
      <table><tbody id="mute"><tr><td>Flour</td><td>Water</td></tr></tbody></table><ul id="week"><li>Mon <ul id="monday"><li>Rye</li></ul></li><li>Tue</li><li>Wed</li></ul>
      <table><tbody id="month">${MONTH}</tbody></table>
      <div id="photo"><p id="over">From the oven</p></div>`,
  },
  {
    // The fields of a form, its buttons and the days of a week are as many as they are, and there can be more things on some of the days. Of the ovens the first has more loaves than the others.
    // Each thing of the row has room, and the row has none for so many.
    stress: 'many', done: ['row: 3 to 12', 'wraps: 2 to 8', 'ovens: 2 to 8', 'first: 1 to 4', 'friday: 1 to 4', 'some: 3 to 12', 'queue: 3 to 12'], flaws: ['spill row'],
    styles: '.row { display: flex; gap: 10px } .row > li { flex: none; width: 150px } #wraps { flex-wrap: wrap }',
    body: `<ul class="row" id="row"><li>Rye</li><li>Spelt</li><li>Oats</li></ul><ul class="row" id="wraps"><li>Rye</li><li>Spelt</li></ul>
      <ul id="ovens"><li>By the door <ul id="first"><li>Rye</li></ul></li><li>By the wall <ul><li>Oats</li></ul></li></ul>
      <ul id="week"><li>December 25, Fri <ul id="friday"><li>Rye</li></ul></li><li>December 26, Sat <ul><li>Oats</li></ul></li><li>December 27, Sun</li></ul>
      <ul id="some"><li>Monday, for the school</li><li>Thursday, for the market</li><li>Friday, for the gate</li></ul>
      <table><tbody id="queue"><tr><td>1</td><td>Ada</td></tr><tr><td>2</td><td>Ben</td></tr><tr><td>3</td><td>Cho</td></tr></tbody></table>
      <form><div class="field"><label>Name <input></label></div><div class="field"><label>Phone <input></label></div><div class="bar"><button>Order</button> <button>Cancel</button></div></form>`,
  },
  {
    // Lines whose height is written in px keep clear of each other.
    stress: 'large', done: [], flaws: ['clipped cut'],
    styles: '#cut { height: 30px; overflow: hidden } #lines { width: 240px; line-height: 24px }',
    body: '<p id="cut">Pay by the gate</p><p id="free">We bake at night</p><p id="lines">Flour, water and salt, and a night of rest</p>',
  },
]

const sheetOf = ({ styles, body }: Case): string =>
  `<style>* { box-sizing: border-box } ul { margin: 0 0 20px; padding: 0; list-style: none } input, button { font: inherit } button { padding: 12px 20px } input { padding: 12px; border: 2px solid #222 } ${styles}</style>
  <body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif">${body}`

const under = (eyes: Browser, html: string, stress: Stress, at?: string, foundation?: Job['foundation']) => openHand(eyes, noFonts)
  .under({ html, lang: 'en', foundation, parts: [], assets: new Map(), frames: [] }, FRAME, { stress, at, scale: 1 })
async function changed(...asked: Parameters<typeof under>): Promise<Stressed> {
  const came = await under(...asked)
  return 'done' in came ? came : assert.fail(`nothing was changed: ${JSON.stringify(came)}`)
}

function namesOf(done: Done, idOf: (mark?: string) => string): string[] {
  switch (done.stress) {
    case 'long': case 'short': return (['words', 'names', 'amounts'] as const).map(what => `${what} ${done.now[what]}`)
    case 'many': return done.lists.map(({ at, was, is }) => `${idOf(at)}: ${was} to ${is}`)
    case 'empty': return [...done.lists.map(({ at, says }) => `${idOf(at)}: ${says ? `${idOf(says.at)} says ${says.words}` : 'nothing says so'}`), `photographs ${done.pictures}`]
    case 'large': return []
  }
}

test('what goes wrong only with other content is told, and what was changed', PATIENT, async t => {
  const eyes = await startBrowser(program!)
  t.after(() => eyes.close())
  for (const one of CASES) await t.test(one.stress, async () => {
    const html = sheetOf(one), { idOf } = idsIn(html), { done, flaws, picture } = await changed(eyes, html, one.stress)
    assert.deepEqual(namesOf(done, idOf), one.done)
    assert.deepEqual(flaws.map(f => `${f.check} ${idOf(f.at)}`), one.flaws)
    assert.ok(picture.width && picture.height)
  })

  await t.test('numbers in a list or in another table do not make a month', async () => {
    const numbered = (from: number, count: number) =>
      Array.from({ length: count }, (_, i) => `<tr><td>${from + i}</td><td>Order</td></tr>`).join('')
    const weeks = (day: (i: number) => string) => Array.from({ length: 4 }, (_, w) =>
      '<tr>' + Array.from({ length: 7 }, (_, i) => `<td>${day(w * 7 + i + 1)}</td>`).join('') + '</tr>').join('')
    const dates = weeks(i => `<time datetime="2026-02-${String(i).padStart(2, '0')}">${i}</time>`)
    const html = `<table><tbody id="orders">${numbered(1, 28)}</tbody></table>
      <table><tbody id="one">${numbered(1, 14)}</tbody><tbody id="two">${numbered(15, 14)}</tbody></table>
      <table><tbody id="seats">${weeks(String)}</tbody></table>
      <table><tbody id="days">${dates}</tbody></table>
      <table><tbody id="month">${MONTH}</tbody></table>`
    const { idOf, markOf } = idsIn(html)
    const many = (await changed(eyes, html, 'many')).done
    assert.ok(many.stress === 'many')
    assert.deepEqual(many.lists.map(list => [idOf(list.at), list.was]), [
      ['orders', 28], ['one', 14], ['two', 14], ['seats', 4],
    ])
    assert.ok(many.lists.every(list => list.is > list.was))
    const empty = (await changed(eyes, html, 'empty')).done
    assert.ok(empty.stress === 'empty')
    assert.deepEqual(empty.lists.map(l => [idOf(l.at), l.was]), [['orders', 28], ['one', 14], ['two', 14], ['seats', 4]])
    const scoped = (await changed(eyes, html, 'empty', markOf('two'))).done
    assert.ok(scoped.stress === 'empty')
    assert.deepEqual(scoped.lists.map(l => idOf(l.at)), ['two'])
  })

  await t.test('calendar padding and event lists keep their own scope', async () => {
    const days = Array.from({ length: 42 }, (_, i) => String((i + 28) % 30 + 1))
    const table = (id: string, cells: string[]) => {
      const rows = Array.from({ length: Math.ceil(cells.length / 7) }, (_, i) =>
        '<tr>' + cells.slice(i * 7, i * 7 + 7).map(day => `<td>${day}</td>`).join('') + '</tr>')
      return `<table><tbody id="${id}">${rows.join('')}</tbody></table>`
    }
    const padded = days.slice(0, 35).map((day, i) => i < 2 || i >= 32 ? '' : day)
    const html = table('blank', padded)
      + table('spans', padded).replace('<td></td><td></td>', '<td colspan="2"></td>')
      + table('six', days)
      + table('last', padded.slice(0, 32))
      + table('events', days.map((day, i) => {
        if (i === 13) return day + '<ul id="appointments"><li>Rye</li></ul>'
        if (i === 14) return day + '<ul id="tomorrow"><li>Oats</li></ul>'
        return day
      }))
      + '<ul id="lastRow" style="display:grid;grid-template-columns:repeat(7,1fr)">'
      + padded.slice(0, 32).map(day => `<li>${day}</li>`).join('') + '</ul>'
      + '<ul id="grid" style="display:grid;grid-template-columns:repeat(7,1fr)">'
      + days.map(day => `<li>${day}</li>`).join('') + '</ul>'
      + '<ul id="vertical">' + days.map(day => `<li>${day}</li>`).join('') + '</ul>'
    const { idOf } = idsIn(html)
    for (const stress of ['many', 'empty'] as const) {
      const { done } = await changed(eyes, html, stress)
      assert.ok(done.stress === 'empty' || done.stress === 'many')
      const expected = stress === 'many'
        ? [['appointments', 1], ['vertical', 42]]
        : [['appointments', 1], ['tomorrow', 1], ['vertical', 42]]
      assert.deepEqual(done.lists.map(list => [idOf(list.at), list.was]), expected)
    }
    const scoped = (await changed(eyes, html, 'many', idsIn(html).markOf('tomorrow'))).done
    assert.ok(scoped.stress === 'many')
    assert.deepEqual(scoped.lists.map(list => idOf(list.at)), ['tomorrow'])
  })

  await t.test('a wrapper or an implicit tbody does not hide the list message', async () => {
    const html = `<style>p { display:none } body:not(:has(li, td)) p { display:block }</style>
      <section><table id="orders"><tr><td>Rye</td></tr></table><p id="noOrders">No orders</p></section>
      <article><div class="scroll"><ul id="loaves"><li>Oats</li></ul></div><p id="noLoaves">No loaves</p></article>
      <table id="delivery" aria-describedby="noDeliveries"><tr><td>Spelt</td></tr></table>
      <aside><p id="noDeliveries">No deliveries</p></aside>`
    const { idOf } = idsIn(html)
    const { done } = await changed(eyes, html, 'empty')
    assert.ok(done.stress === 'empty')
    assert.deepEqual(done.lists.map(l => [idOf(l.at), l.says && idOf(l.says.at)]), [
      ['orders', 'noOrders'], ['loaves', 'noLoaves'], ['delivery', 'noDeliveries'],
    ])
    const bare = `<style>p { display:none } body:not(:has(li)) p { display:block }</style>
      <p id="far">Page updated</p><hr><ul><li>Oats</li></ul><p id="next">Nothing baked today</p>`
    const alone = (await changed(eyes, bare, 'empty')).done
    assert.ok(alone.stress === 'empty')
    assert.deepEqual(alone.lists.map(l => l.says && idsIn(bare).idOf(l.says.at)), ['next'])
  })

  await t.test('only an associated message accounts for an emptied list', async () => {
    const html = `<style>
      #global, #specific, #common { display: none }
      body:has(#left:empty) :is(#global, #specific, #common) { display: block }
      #number:empty::after { content: "0" }
    </style>
    <ul id="left"><li>Rye</li></ul><ul id="right"><li>Oats</li></ul>
    <ul id="number"><li>Spelt</li></ul>
    <ul id="linked" aria-describedby="specific"><li>Beans</li></ul>
    <ul id="both" aria-details="common"><li>Corn</li></ul>
    <ul id="also" aria-describedby="common"><li>Rice</li></ul>
    <p id="global">Order status changed</p><p id="specific">No beans</p><p id="common">No grain</p>`
    const { idOf, markOf } = idsIn(html)
    const all = (await changed(eyes, html, 'empty')).done
    assert.ok(all.stress === 'empty')
    const messages = all.lists.map(l => [idOf(l.at), l.says && idOf(l.says.at)])
    assert.deepEqual(messages, [
      ['left', undefined], ['right', undefined], ['number', undefined],
      ['linked', 'specific'], ['both', 'common'], ['also', 'common'],
    ])
    const scoped = (await changed(eyes, html, 'empty', markOf('left'))).done
    assert.ok(scoped.stress === 'empty')
    assert.deepEqual(scoped.lists.map(l => l.says), [undefined])
  })

  await t.test('one element, by its mark', async () => {
    const html = sheetOf(CASES.find(one => one.stress === 'long')!), { markOf } = idsIn(html), at = markOf('free')
    const { done, flaws, shown } = await changed(eyes, html, 'long', at)
    assert.deepEqual([namesOf(done, String), flaws, shown], [['words 1', 'names 1', 'amounts 0'], [], at])
    assert.deepEqual(await under(eyes, html, 'many', markOf('pale')), { missing: false })
    assert.deepEqual(await under(eyes, html, 'long', 'e99'), { missing: true })
  })

  await t.test('what its foundation promises', async () => {
    // Without its loaves the page says so in small letters. With more of them it is longer, and that is not its fault.
    const html = '<style>li { height: 80px } #none { display: none; font-size: 10px } body:not(:has(li)) #none { display: block }</style><ul><li>Rye</li><li>Spelt</li><li>Oats</li></ul><p>Baked today</p><p id="none">Nothing baked today</p>'
    const breaks = async (promise: string, stress: Stress) => (await changed(eyes, html, stress, undefined, decided(`foundation a\nkeep ${promise}`))).broken.size > 0
    assert.deepEqual([await breaks('smallest >= 12px', 'empty'), await breaks('screens <= 1', 'many')], [true, false])
  })

  await t.test('a page that comes to be longer than a picture can be', async () => {
    // Three things become twelve.
    for (const high of [100, 2000]) {
      const came = await changed(eyes, `<style>body, ul { margin: 0; padding: 0 } li { height: ${high}px }</style><ul><li>Rye</li><li>Spelt</li><li>Oats</li></ul>`, 'many')
      assert.equal(came.long, 12 * high)
      assert.equal(tellStress(String(FRAME.width), undefined, came).some(line => line.includes(String(came.long)) && line.includes(String(TALLEST))), came.long > TALLEST)
    }
  })
})

test('a question for other content is answered with a picture, or with why there is none', PATIENT, async t => {
  const { hello, ask, told, draft, drawn } = await start(t)
  await hello()
  const look = { ask: 'look', draft: await draft('<ul><li>통밀 사워도우</li><li>호밀빵</li></ul><p>아침 일곱 시에 엽니다.</p>'), frame: '390', scale: 1 } as const
  for (const stress of ['long', 'empty'] as const) assert.equal((await drawn.get((await told({ ...look, stress })).picture))?.toString('latin1', 8, 12), 'WEBP')
  const why = async (more: object) => { const answer = await ask({ ...look, ...more }); return 'no' in answer && answer.no.why }
  assert.deepEqual([await why({ stress: 'many', at: 'e4' }), await why({ stress: 'long', state: 'hover' })], ['no_place', 'bad_question'])
})
