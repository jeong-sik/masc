// What is told of a page that opens: what moves by itself and when, how that
// stands at an instant, and what in it can harm.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { type Move, stopAt } from '../src/eyes/opening.ts'
import { SMALL } from '../src/flashes.ts'
import type { Strip } from '../src/moments.ts'
import { openHand } from '../src/studio.ts'
import { idsIn } from './ids.ts'
import { browser as program, drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }, FRAME = { width: 600, height: 500, fixed: false, dark: false }
const sheetOf = (styles: string, body: string): string => `<style>${styles}</style><body style="margin:60px 20px 20px;background:#fff;color:#222;font:18px/1.5 sans-serif">${body}`

const after = (eyes: Browser, html: string, moments: readonly number[], at?: string) => openHand(eyes, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) })
  .after({ html, lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames: [] }, FRAME, { moments, at, scale: 1 })
async function opened(...asked: Parameters<typeof after>): Promise<Strip> {
  const came = await after(...asked)
  return 'moves' in came ? came : assert.fail(`nothing moves: ${JSON.stringify(came)}`)
}

// The rule for less movement reaches the words, and neither what spins nor the drawing, which no style can stop.
const OPENS = sheetOf(`
  @keyframes rise { from { opacity: 0; transform: translateY(40px) } }
  @keyframes spin { to { rotate: 360deg } }
  #first { animation: rise 400ms linear 100ms backwards } #late { animation: rise 400ms linear 200ms }
  #spins, #held { width: 40px; height: 40px; background: #a33; animation: spin 1s linear infinite } #held { animation-play-state: paused }
  #comes { transition: opacity 500ms linear; @starting-style { opacity: 0 } } #still:hover { rotate: 5deg; transition: rotate 1s }
  @media (prefers-reduced-motion: reduce) { #first, #late { animation: none } #comes { transition: none } }`, `
  <h1 id="first">Rye</h1><p id="late">Baked in the night</p><p id="comes">Open from seven</p><p id="still">By the gate</p><div id="spins"></div><div id="held"></div>
  <svg id="drawn" width="60" height="60"><circle cx="30" cy="30" r="10"><animate attributeName="r" from="10" to="20" dur="1s" fill="freeze"/></circle></svg>`)

test('what moves by itself is told, and how it stands at an instant', PATIENT, async t => {
  const eyes = await startBrowser(program!)
  t.after(() => eyes.close())
  const { idOf, markOf } = idsIn(OPENS), named = (all: readonly Move[]) => all.map(({ at, part, by }) => `${idOf(at)}${part} ${by}`).sort()

  await t.test('a page', async () => {
    const { moves, ends, rest, stands, restless, lights, picture } = await opened(eyes, OPENS, [500, 0, 300])
    assert.deepEqual(named(moves), ['comes transition', 'drawn > circle animate', 'first rise', 'late rise', 'spins spin'])
    assert.deepEqual([ends, lights, named(restless)], [1000, { often: [], flashes: [], unseen: [] }, ['drawn > circle animate', 'spins spin']])
    assert.deepEqual(moves.filter(m => m.jumps).map(m => idOf(m.at)), ['late'], 'what is seen before it begins')
    assert.deepEqual([...stands, rest].map(s => s.ms), [0, 300, 500, 1001])
    const stood = (id: string, property: string) => {
      const i = moves.findIndex(m => idOf(m.at) === id), j = moves[i]!.changes.findIndex(c => c.property === property)
      return [...stands, rest].map(({ values }) => values[i]![j])
    }
    assert.deepEqual(stood('first', 'transform'), ['matrix(1, 0, 0, 1, 0, 40)', 'matrix(1, 0, 0, 1, 0, 20)', 'none', 'none'])
    assert.deepEqual(stood('late', 'opacity'), ['1', '0.25', '0.75', '1'])
    assert.deepEqual(stood('comes', 'opacity'), ['0', '0.6', '1', '1'])
    assert.deepEqual(stood('drawn', 'r'), ['10px', '13px', '15px', '20px'])
    assert.deepEqual(stood('spins', 'rotate').slice(1, 3), ['108deg', '180deg'])
    assert.ok(picture.width && picture.height)
  })

  await t.test('one element, by its mark', async () => {
    const first = markOf('first'), { moves, shown, region, rest } = await opened(eyes, OPENS, [0, 300], first)
    assert.deepEqual([named(moves), shown], [['first rise'], first])
    assert.ok(rest.around && region.y + region.height >= rest.around.bottom + 40, 'all of its way is seen')
    assert.deepEqual(await after(eyes, OPENS, [0], markOf('still')), { missing: false })
    assert.deepEqual(await after(eyes, OPENS, [0], 'e99'), { missing: true })
    assert.deepEqual(await after(eyes, sheetOf('', '<p>Rye</p>'), [0]), { missing: false })
  })

  await t.test('what waits until somebody scrolls there', async () => {
    const html = sheetOf(`@keyframes rise { from { opacity: 0 } } h1 { margin-top: 900px; timeline-trigger: --seen view(); animation: rise 400ms linear both; animation-trigger: --seen play-once }`, '<h1>Rye</h1>')
    const { moves, stands } = await opened(eyes, html, [100])
    assert.deepEqual(moves.map(({ when, changes }) => [when, changes.map(c => c.property)]), [['view', ['opacity']]])
    assert.deepEqual(stands.map(s => s.values), [[['0.25']]], 'it is shown as if somebody had come')
  })

  await t.test('light that flashes', async () => {
    // The pale one changes more often, and hardly any light comes and goes with that.
    const styles = `@keyframes blink { 50% { background: #fff } } @keyframes fade { 50% { background: #f4f4f4 } } div { height: 60px; background: #000; animation: blink 200ms steps(1) infinite }
      #large { height: 300px } #small { width: 60px } #pale { background: #fff; animation: fade 150ms steps(1) infinite }`
    for (const [id, isSafe, below] of [['large', false, 0], ['small', true, 0], ['large', false, 2000]] as const) {
      const html = sheetOf(styles, `<div id="pale"></div><p style="margin-bottom: ${below}px">Rye</p><div id="${id}"></div>`), { idOf } = idsIn(html), { lights: { often, flashes, unseen } } = await opened(eyes, html, [0])
      assert.deepEqual([often.map(m => idOf(m.at)), unseen], [['pale', id], []])
      assert.deepEqual(flashes.map(({ by, times, area }) => [by.map(m => idOf(m.at)), times, area <= SMALL]), [[[id], 5, isSafe]], `${id}, ${below}px below`)
    }
  })
})

test('an instant is drawn as it is then, however often it is asked for', PATIENT, async t => {
  const eyes = await startBrowser(program!)
  t.after(() => eyes.close())
  // One box goes with the time, one with the scroll, and one with the time from when it is seen, which it is at once. The last goes with its way over the screen, and lies below it.
  const html = `<style>@keyframes go { to { translate: 300px } } div { width: 40px; height: 40px; background: #000; animation: go linear both } #time { animation-duration: 1s } #scroll { animation-timeline: scroll(root) } #seen { animation-duration: 1s; timeline-trigger: --seen view(); animation-trigger: --seen play-once }
    #way { position: absolute; top: 1000px; animation-timeline: view() }</style><body style="margin:0;height:3000px;background:#fff"><div id="time"></div><div id="scroll"></div><div id="seen"></div><div id="way"></div>`
  const sheet = await draw(eyes, compose({ html, lang: 'en', css: '', parts: [], assets: new Map() }).drawn)
  try {
    await sheet.see(FRAME)
    const left = async (y: number) => { const { data, channels, width } = await sheet.pixels({ x: 0, y, width: FRAME.width, height: 1 }); return Array.from({ length: width }, (_, x) => data[x * channels]!).findIndex(light => light < 128) }
    for (const [ms, below, time] of [[0, false, 0], [250, false, 75], [900, false, 270], [250, true, 75], [5000, false, 300]] as const) {
      await sheet.run(stopAt, ms, below)
      // Time goes by while the first two pictures are taken.
      assert.deepEqual([await left(20), await left(60), await left(100)], [time, 0, time], `where they begin after ${ms}ms`)
      if (below) assert.equal(await left(1020), 150, 'in the middle of the screen it has gone half of its way')
    }
  } finally { await sheet.close() }
})

test('a question for instants is answered with a picture, or with why there is none', PATIENT, async t => {
  const { hello, ask, told, draft, drawn } = await start(t)
  await hello()
  const look = { ask: 'look', draft: await draft('<style>@keyframes rise { from { opacity: 0 } } h1 { animation: rise 600ms }</style><h1>통밀 사워도우</h1><p>아침 일곱 시에 엽니다.</p>'), frame: '390', scale: 1 } as const
  assert.equal((await drawn.get((await told({ ...look, moments: [0, 300] })).picture))?.toString('latin1', 8, 12), 'WEBP')
  const why = async (more: object) => { const answer = await ask({ ...look, ...more }); return 'no' in answer && answer.no.why }
  assert.deepEqual([await why({ moments: [0], at: 'e2' }), await why({ moments: [0], state: 'hover' }), await why({ moments: Array.from({ length: 13 }, (_, i) => i) })], ['no_place', 'bad_question', 'bad_question'])
})
