// A page in several cases beside each other: each picture shows its own, and
// who is brought into a state where nobody is named.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { openHand } from '../src/studio.ts'
import { idsIn } from './ids.ts'
import { browser, drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }
const COLOURS = { grey: [136, 136, 136], red: [255, 0, 0], green: [0, 170, 0], yellow: [255, 204, 0], blue: [0, 0, 255] }

test('each case is drawn as itself, after the page at rest', PATIENT, async t => {
  const { hello, ask, told, draft, drawn } = await start(t), eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  await hello()
  // Above is a button and below a list. Each case changes the colour of one of them, and only as long as it is there.
  const page = `<style>body { margin: 0 } button, ul { display: block; box-sizing: border-box; width: 300px; height: 100px; margin: 0; border: 0; padding: 0; outline: 0 }
    button { background: #888 } button:hover { background: #f00 } button:focus { background: #0a0 } ul { background: #fc0; color: #fc0; font-size: 12px } ul:empty { background: #00f }</style>
    <button aria-label="Order"></button><ul><li>Rye</li><li>Oats</li></ul>`
  const look = { ask: 'look', draft: await draft(page), frame: '300x200', scale: 1 } as const, both = await ask({ ...look, cases: [{ state: 'hover', stress: 'empty' }] })
  assert.equal('no' in both && both.no.why, 'bad_question')

  const seen = await told({ ...look, cases: [{ state: 'hover' }, { stress: 'empty' }, { state: 'focus' }] })
  const sheet = await draw(eyes, `<!doctype html><style>body,img{display:block;margin:0}</style><img src="data:image/webp;base64,${(await drawn.get(seen.picture))!.toString('base64')}">`)
  try {
    await sheet.see({ width: seen.width, height: seen.height, fixed: true, dark: false })
    const { data, channels, width, height } = await sheet.pixels(), NEAR = 40, WIDE = 100, HIGH = 50
    const colourAt = (x: number, y: number) => Object.entries(COLOURS).find(([, rgb]) => rgb.every((v, i) => Math.abs(data[(y * width + x) * channels + i]! - v) < NEAR))?.[0]
    /** The colours along a row, where they are wide enough to be one of the pictures. */
    const along = (y: number): string => {
      const runs: { readonly colour: string | undefined; wide: number }[] = []
      for (let x = 0; x < width; x++) { const colour = colourAt(x, y), run = runs.at(-1); if (run && run.colour === colour) run.wide++; else runs.push({ colour, wide: 1 }) }
      return runs.filter(run => run.colour && run.wide > WIDE).map(run => run.colour).join(' ')
    }
    const rows = [...Map.groupBy(Array.from({ length: height }, (_, y) => along(y)), row => row)].filter(([row, all]) => row && all.length > HIGH)
    assert.deepEqual(rows.map(([row]) => row), ['grey red grey green', 'yellow yellow blue yellow'])
  } finally { await sheet.close() }
})

test('where nobody is named, a page is brought into a state as somebody can meet it', PATIENT, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  // All boxes can be checked, one of the days and one of the hours, and each of them can be disabled. Of links that are alike one is pointed at, and one thing opens.
  const html = `<label><input type="checkbox" id="rye"> Rye</label> <label><input type="checkbox" id="oats"> Oats</label>
    <label><input type="radio" name="day" id="friday"> Friday</label> <label><input type="radio" name="day" id="monday"> Monday</label>
    <label><input type="radio" name="hour" id="nine"> Nine</label> <label><input type="radio" name="hour" id="ten"> Ten</label> <a id="more" href="/more">More</a> <a id="news" href="/news">News</a>
    <details id="when"><summary id="folds">When</summary><p>At six in the evening</p></details><details id="where"><summary>Where</summary><p>At the bridge</p></details>`
  const { idOf } = idsIn(html), hand = openHand(eyes, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) })
  const cases = await hand.cases({ html, lang: 'en', foundation: undefined, parts: [], assets: new Map(), frames: [] }, { width: 600, height: 500, fixed: false, dark: false },
    { cases: [{ state: 'checked' }, { state: 'disabled' }, { state: 'hover' }, { state: 'open' }], at: undefined, scale: 1 })
  const on = cases?.met.map(({ came }) => ('on' in came ? came.on.map(one => idOf(one.mark)) : []))
  assert.deepEqual(on, [['rye', 'oats', 'friday', 'nine'], ['rye', 'oats', 'friday', 'monday', 'nine', 'ten'], ['more', 'folds'], ['when']])
})
