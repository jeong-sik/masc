// What is told of elements while something happens to them: what shows it and
// what does not, what goes wrong only then, and that nothing of it stays.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { HELD, readAble, waitedOn } from '../src/eyes/able.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { holding } from '../src/eyes/hold.ts'
import { draw, TALLEST } from '../src/eyes/look.ts'
import { MARK } from '../src/expand.ts'
import type { State } from '../src/protocol.ts'
import type { States } from '../src/states.ts'
import { type Job, openHand } from '../src/studio.ts'
import { tellStates } from '../src/tell-states.ts'
import { decided } from './decided.ts'
import { idsIn } from './ids.ts'
import { browser as program, drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }, FRAME = { width: 800, height: 500, fixed: false, dark: false }, INK = '#222'

/** Elements go by their ids here. */
interface Case {
  readonly state: State
  readonly styles: string
  readonly body: string
  /** Those that look otherwise in the state, and those that do not. No other is tried. */
  readonly shows: readonly string[]
  readonly hides: readonly string[]
  /** Those that are written so. */
  readonly written?: readonly string[]
  /** Those that begin to move. What goes with the scroll does not begin with a state. */
  readonly moves?: readonly string[]
  /** What goes wrong only then, and where. */
  readonly flaws?: readonly string[]
  /** Of whom something is said that comes from this rule of WCAG. */
  readonly told?: readonly (readonly [rule: string, whom: readonly string[]])[]
}
const TABS = `<div role="tablist"><button role="tab" id="day" aria-selected="true" aria-controls="of-day">Today</button> <button role="tab" id="week" aria-selected="false" aria-controls="of-week">This week</button></div>
  <p role="tabpanel" id="of-day">Rye and spelt</p><p role="tabpanel" id="of-week" hidden>Rye, spelt, oats and a loaf of buckwheat on Friday</p>`
const CASES: readonly Case[] = [
  {
    state: 'hover', shows: ['kept', 'pale', 'grows', 'card', 'turns'], hides: ['same'], moves: ['turns'], flaws: ['contrast pale'],
    styles: `@media (hover: hover) { #kept:hover { background: ${INK}; color: #fff } } #pale:hover { color: #bbb } #grows:hover { padding: 24px 20px } #card:hover b { color: #a33 }
      @keyframes turn { to { rotate: 8deg } } #turns:hover { animation: turn 1s infinite }
      @keyframes fill { from { scale: 0 1 } } #bar { position: fixed; inset: 0 0 auto; height: 4px; animation: fill linear both; animation-timeline: scroll(root) }`,
    body: `<button id="kept">Order</button> <button id="pale">Choose</button> <button id="same">Cancel</button> <button id="turns">Again</button>
      <p id="card"><b>9,000</b> for a loaf of rye</p><button id="grows">Bake</button><div id="bar"></div>`,
  },
  {
    state: 'focus', shows: ['skip', 'ring', 'faint'], hides: ['none', 'typed'], told: [['2.4.7', ['none']], ['2.4.13', ['faint']]],
    styles: `#skip { position: absolute; left: -999px; top: 10px } #skip:focus { left: 20px } #ring:focus-visible { outline: 3px solid #05c; outline-offset: 2px } #none:focus-visible, #typed:focus-visible { outline: none } #faint:focus-visible { outline: 2px solid #eee }`,
    body: `<a id="skip" href="#goods">To the goods</a> <button id="ring">Order</button> <button id="none">Choose</button> <button id="faint">Cancel</button>
      <button disabled>Later</button> <input id="typed" aria-label="Name"><h2 id="goods">Goods</h2>`,
  },
  {
    // Of two that no rule tells apart, one is tried.
    state: 'pressed', shows: ['sinks'], hides: ['flat'], styles: '.low:active { translate: 0 2px }',
    body: '<button class="low" id="sinks">Order</button> <button class="low" id="sinks-too">Choose</button> <button id="flat">Cancel</button>',
  },
  {
    // Buttons that look the same open different things. The dialog has no name, and while it is open nobody hears the title and the main part of the page.
    state: 'open', shows: ['folded', 'unfolded', 'asks', 'maps', 'leads'], hides: ['nothing'], written: ['unfolded'], flaws: ['contrast faint', 'named ask'],
    styles: '#more { display: none } #more:target { display: block } #faint { color: #bbb } dialog::backdrop { background: rgb(0 0 0 / .7) }',
    body: `<main><h1>Slow bread</h1><details id="folded"><summary>When</summary><p>At six in the evening</p></details> <details id="unfolded" open><summary>Where</summary><p>At the bridge</p></details>
      <button id="asks" commandfor="ask" command="show-modal">Cancel</button> <button id="maps" popovertarget="map">Map</button> <button id="nothing" aria-expanded="false">Menu</button>
      <a id="leads" href="#more">More</a><p id="more">Flour, water and salt</p></main>
      <dialog id="ask"><nav>Rye or spelt</nav><h2>Your order</h2><p id="faint">Shall it be cancelled?</p></dialog><div id="map" popover><p>Past the bridge</p></div>`,
  },
  {
    state: 'checked', shows: ['picked', 'one', 'two', 'held', 'day', 'week'], hides: ['lost'], written: ['one', 'day'],
    styles: `.hidden input { position: absolute; opacity: 0 } .hidden span { padding: 4px 12px } #picked:checked + span, [aria-pressed="true"], [aria-selected="true"] { background: ${INK}; color: #fff }`,
    body: `<label class="hidden"><input type="checkbox" id="picked"><span>Sliced</span></label> <label class="hidden"><input type="checkbox" id="lost"><span>Wrapped</span></label>
      <label><input type="radio" name="size" id="one" checked> One</label> <label><input type="radio" name="size" id="two"> Two</label> <button id="held" aria-pressed="false">Remember</button> ${TABS}`,
  },
  {
    // What cannot be used may be pale.
    state: 'disabled', shows: ['dims', 'said'], hides: ['same', 'off'], written: ['off', 'said'],
    styles: '#dims:disabled { opacity: .3 } [aria-disabled="true"] { background: #ddd }',
    body: '<button id="dims">Order</button> <button id="same">Choose</button> <button id="off" disabled>Sold out</button> <button id="said" aria-disabled="true">Closed</button>',
  },
  {
    state: 'wrong', shows: ['spoken', 'red'], hides: ['bare'], told: [['3.3.1', ['bare', 'red']]],
    styles: '.why { display: none; color: #a11 } p:has(#spoken:user-invalid) .why { display: block } #red:user-invalid { border-color: #c00 }',
    body: `<form action="#"><p><input id="spoken" type="email" required aria-label="Mail"> <span class="why">Write it like name@example.com</span></p>
      <p><input id="red" required aria-label="Phone"></p><p><input id="bare" aria-label="Name"></p></form>`,
  },
]

const sheetOf = (styles: string, body: string): string => `<style>* { box-sizing: border-box } button, input { font: inherit; color: inherit } button { padding: 12px 20px; border: 2px solid ${INK}; background: #fff }
  input:not([type]), [type="email"] { padding: 12px; border: 2px solid ${INK}; background: #fff } ${styles}</style><body style="margin:60px 20px 20px;background:#fff;color:${INK};font:18px/1.5 sans-serif">${body}`

const during = (eyes: Browser, html: string, state: State, at?: string, foundation?: Job['foundation']) =>
  openHand(eyes, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) }).during({ html, lang: 'en', foundation, parts: [], assets: new Map(), frames: [] }, FRAME, { state, at, scale: 1 })
async function triedOn(...asked: Parameters<typeof during>): Promise<States> {
  const came = await during(...asked)
  return 'tried' in came ? came : assert.fail(`nothing was tried: ${JSON.stringify(came)}`)
}

/** All that a state could leave behind. Runs inside the page. */
const asItIs = () => [...document.querySelectorAll('*')].map(e => [
  e.localName, ...e.getAttributeNames().sort().map(name => `${name}=${e.getAttribute(name)}`), e.matches(':modal, :popover-open'),
  ...(e instanceof HTMLInputElement ? [e.checked, e.validationMessage] : []),
])

test('what becomes of elements in a state is told, and nothing of it stays', PATIENT, async t => {
  const eyes = await startBrowser(program!)
  t.after(() => eyes.close())
  for (const { state, styles, body, shows, hides, written = [], moves = [], flaws = [], told = [] } of CASES) {
    const html = sheetOf(styles, body), { idOf } = idsIn(html)
    await t.test(state, async () => {
      const came = await triedOn(eyes, html, state), { tried } = came, ids = (all: typeof tried) => all.map(one => idOf(one.mark)).sort()
      assert.deepEqual(ids(tried.filter(one => one.noticed.points)), shows.toSorted(), 'those that show it')
      assert.deepEqual(ids(tried.filter(one => !one.noticed.points)), hides.toSorted(), 'those that do not')
      assert.deepEqual(ids(tried.filter(one => one.was)), written.toSorted(), 'those that are written so')
      assert.deepEqual(ids(tried.filter(one => one.moves.length)), moves.toSorted(), 'those that move')
      assert.deepEqual(came.flaws.map(f => `${f.check} ${idOf(f.at)}`), flaws)
      const lines = tellStates(state, String(FRAME.width), came)
      for (const [rule, whom] of told) {
        const said = lines.filter(line => line.includes(rule)).join('\n')
        assert.deepEqual(ids(tried.filter(({ mark }) => new RegExp(`\\b${mark}\\b`).test(said))), whom.toSorted(), rule)
      }
    })
    await t.test(`${state}, and then no more`, async () => {
      const sheet = await draw(eyes, compose({ html, lang: 'en', css: '', parts: [], assets: new Map() }).drawn)
      try {
        const { worn: { rules }, whole } = await sheet.see(FRAME), look = async () => ({ page: await sheet.run(asItIs), points: (await sheet.pixels()).data }), rest = await look()
        const found = await sheet.run(readAble, state, null, waitedOn(rules, state), rules.map(r => r.selector).join(' '), whole.height, false, MARK, HELD), hold = await holding(sheet)
        for (const i of found!.able.keys()) { await hold.put(state, [i]); await hold.back() }
        const after = await look()
        assert.deepEqual(after.page, rest.page)
        assert.ok(Buffer.from(after.points).equals(rest.points), 'the page looks as it did')
      } finally { await sheet.close() }
    })
  }

  await t.test('one element, by its mark', async () => {
    const html = sheetOf('#card:hover { background: #eee } #grows:hover { padding: 24px 20px }',
      `<p id="card">Rye <a id="inner" href="#">and more of it</a></p><button id="grows">Bake</button><p id="below">Flour and water</p><dialog><button id="shut">Close</button></dialog>`)
    const { idOf, markOf } = idsIn(html), ids = ({ tried }: States) => tried.map(one => idOf(one.mark))
    assert.deepEqual(ids(await triedOn(eyes, html, 'focus', markOf('card'))), ['inner'], 'what in it can have the focus')
    const { tried: [grown] } = await triedOn(eyes, html, 'hover', markOf('grows'))
    assert.ok(grown!.changes.findings.some(f => f.kind === 'place' && f.thing?.mark === markOf('below')), 'what gives way to it')
    const all = await triedOn(eyes, html, 'hover'), inner = all.tried.find(one => idOf(one.mark) === 'inner')
    assert.deepEqual([idOf(inner?.around), inner?.changes.findings], ['card', []], 'what a card does is not told once more of the link in it')
    assert.deepEqual(await during(eyes, html, 'focus', markOf('below')), { missing: false, unseen: [] })
    assert.deepEqual(await during(eyes, html, 'hover', markOf('shut')), { missing: false, unseen: [markOf('shut')] })
    assert.deepEqual(await during(eyes, html, 'hover', 'e99'), { missing: true, unseen: [] })
  })

  await t.test('a tab that is chosen takes the choice and the place of the panel from another', async () => {
    const html = sheetOf('[aria-selected="true"] { background: #222; color: #fff }', TABS), { markOf } = idsIn(html), { tried: [week] } = await triedOn(eyes, html, 'checked', markOf('week'))
    const shown = (id: string) => week!.changes.laid.things.filter(thing => thing.mark === markOf(id)).map(({ was, is }) => [was, is].map(one => !!one?.node))
    assert.deepEqual([shown('of-day'), shown('of-week')], [[[true, false]], [[false, true]]])
    assert.ok(week!.changes.findings.some(f => f.thing?.mark === markOf('day')), 'the other looks otherwise too')
  })

  await t.test('what its foundation promises', async () => {
    // Under the pointer each of the two has a shadow, but nobody points at both. The field says in small letters what is wrong.
    const html = sheetOf('#rye:hover, #oats:hover { box-shadow: 0 2px 4px #888 } #why { display: none; font-size: 10px } #day:user-invalid + #why { display: block }',
      '<p id="rye">Rye</p><p id="oats">Oats</p><input id="day" aria-label="Day"><p id="why">Write a day such as Friday</p>')
    const { markOf } = idsIn(html), breaks = async (promise: string, ...asked: readonly [State, string?]) => (await triedOn(eyes, html, asked[0], asked[1], decided(`foundation a\nkeep ${promise}`))).broken.size > 0
    assert.deepEqual([await breaks('shadows <= 1', 'hover'), await breaks('shadows <= 0', 'hover', markOf('rye'))], [false, true])
    assert.deepEqual([await breaks('smallest >= 12px', 'wrong'), await breaks('sizes <= 1', 'wrong'), await breaks('smallest >= 10px', 'wrong')], [true, true, false])
  })

  await t.test('one on a page that is longer than a picture can be', async () => {
    const html = sheetOf(`button:hover { background: ${INK} } #far { height: ${TALLEST}px }`, '<button id="near">Bake</button><div id="far"></div><button id="last">Order</button>'), { markOf } = idsIn(html)
    for (const [id, isMeasured] of [['near', true], ['last', false]] as const) {
      const mark = markOf(id), came = await triedOn(eyes, html, 'hover', mark), [one] = came.tried
      assert.ok(came.tried.length === 1 && one!.mark === mark && one!.noticed.points > 0, id)
      const said = tellStates('hover', String(FRAME.width), came).some(line => line.includes(String(TALLEST)) && new RegExp(`\\b${mark}\\b`).test(line))
      assert.equal(said, !isMeasured, id)
    }
  })
})

test('a question for a state is answered with a picture, or with why there is none', PATIENT, async t => {
  const { hello, ask, told, draft, drawn } = await start(t)
  await hello()
  const look = { ask: 'look', draft: await draft('<button>Order</button>'), frame: '390', scale: 2, state: 'focus' } as const
  assert.equal((await drawn.get((await told(look)).picture))?.toString('latin1', 8, 12), 'WEBP')
  const none = await ask({ ...look, at: 'e9' })
  assert.equal('no' in none && none.no.why, 'no_place')
})
