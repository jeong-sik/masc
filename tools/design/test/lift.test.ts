// A foundation read off something that was made elsewhere.
import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { foundationCss, groundCss } from '../src/carry/styles.ts'
import { toHex } from '../src/colour.ts'
import { compose, face } from '../src/compose.ts'
import { toCss } from '../src/css.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw, type Drawing } from '../src/eyes/look.ts'
import { ground } from '../src/ground.ts'
import { heldAgainst } from '../src/lift/against.ts'
import type { Shown } from '../src/lift/drawn.ts'
import { lift } from '../src/lift/lift.ts'
import { isOurs, regionsOf, statementsOf } from '../src/lift/places.ts'
import { textOf } from '../src/lift/value.ts'
import { frameOf } from '../src/serve/draft.ts'
import { pageOf } from '../src/tree.ts'
import type { Values } from '../src/values.ts'
import { decided } from './decided.ts'
import { letterless } from './letterless.ts'
import { browser as program, drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }
let eyes: Browser
before(async () => { if (program) eyes = await startBrowser(program) })
after(() => eyes?.close())

const read = async (from: 'page' | 'css', text: string) => { const { foundation = '', ...more } = await lift(from, Buffer.from(text), 'bread', 'en', eyes); return { foundation, ...more } }

/** A page as somebody made it, before it had a foundation: with names in some places, and values in all the others. */
const BREAD = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Slow bread</title>
<link rel="stylesheet" href="https://example.invalid/shared.css">
<style>
:root {
  --paper: #fbf8f1; /* flour */
  --night: #2e2419;
  --crust: #b5713a; /* because the crust sells it */
  --hair: color-mix(in oklab, var(--night) 16%, transparent);
  --pad: 24px;
  --room: calc(var(--pad) * 3);
  --face: Georgia, "Times New Roman", serif;
}
* { box-sizing: border-box }
body { margin: 0; background: var(--paper); color: var(--night); font: 17px/1.6 var(--face) }
main { max-width: 1040px; margin: 0 auto; padding: var(--room) var(--pad) }
h1 { font-size: 64px; line-height: 1.05; letter-spacing: -.02em }
h2 { font-size: 28px }
.lead { font-size: 21px; color: #6b5d4c }
.days { display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 1fr)); gap: 20px }
.card { border: 1px solid var(--hair); border-radius: 14px; padding: 20px; background: #f3ecdd; & b { color: #8a5226 } }
.buy { background: var(--crust); color: #fff; border: 0; border-radius: 999px; padding: 12px 28px; font-weight: 700; transition: background .15s ease-out }
.buy:hover { background: #8a5226 }
.ribbon { height: 90px; background: linear-gradient(90deg, #d9a46b, var(--crust) 60%, rgba(46, 36, 25, .4)); box-shadow: inset 0 0 0 2px #8a5226 }
.ribbon::before { content: "since 1998"; display: block; padding: 20px; color: #fbf8f1; font: italic 700 15px/1.2 var(--face) }
.note { font-size: 14px !important; color: rgba(46, 36, 25, .72) }
figure { margin: 40px 0; max-width: 60ch }
.drawn { --pen: 2px; fill: none; stroke: #8a5226; stroke-width: var(--pen) }
@layer late { h2 { color: #8a5226 } }
@page { margin: 12mm }
@keyframes turn { to { --tilt: 9deg } }
@media (prefers-color-scheme: dark) { :root { --paper: #1d1712; --night: #efe6d6 } }
@media (max-width: 700px) { :root { --pad: 16px } h1 { font-size: 40px } .lead { font-size: 18px } }
</style></head><body><main>
<h1>Bread that takes two days</h1>
<p class="lead">Flour, water and salt, and a cold night in the cellar before the oven is lit.</p>
<p>The dough is folded four times and left alone until the morning. What is baked by nine is sold by noon, and there is no second batch.</p>
<p><button class="buy">Order a loaf</button> <button onclick="ask()">Ask a question</button></p>
<h2>This week</h2>
<div class="days">
<div class="card"><b>Tuesday</b><p>Rye with caraway</p></div>
<div class="card"><b>Thursday</b><p>Wheat with walnuts</p></div>
<div class="card" style="background:#fff;color:#8a5226"><b>Saturday</b><p>Whatever is left</p></div>
</div>
<figure><svg viewBox="0 0 120 40" width="240"><defs><linearGradient id="g"><stop offset="0" stop-color="#d9a46b"/><stop offset="1" stop-color="#8a5226"/></linearGradient></defs>
<ellipse cx="20" cy="24" rx="16" ry="10" fill="#b5713a"/><ellipse cx="60" cy="24" rx="16" ry="10" fill="url(#g)"/><ellipse cx="100" cy="24" rx="16" ry="10" fill="#b5713a" stroke="#2e2419"/><g id="ear" class="drawn"><path d="M8 12l4 -8l4 8z"/></g><use href="#ear" x="40"/><use href="#ear" x="80"/></svg>
<figcaption class="note">Three loaves, drawn from memory.</figcaption></figure>
<div class="ribbon"></div>
<table><tr><th>Loaf<th>Price<tr><td>Rye<td>7</table>
<ul><li>No yeast<li>No sugar</ul>
</main><script>document.title = 'late'</script></body></html>`

/** Draws a page on a foundation, as any other sheet is drawn. */
async function drawn<T>(html: string, foundation: string | undefined, work: (on: Drawing) => Promise<T>): Promise<T> {
  const made = foundation === undefined ? undefined : decided(foundation), css = made ? toCss(made.read, made.values) + ground(made.values) : ''
  const page = await draw(eyes, compose({ html, css, lang: 'en', parts: [], assets: new Map() }).drawn)
  try { return await work(page) } finally { await page.close() }
}

/** Colours are rounded once more on the way, most of all at the edges of letters. */
const UNSEEN = 3
/** Reads a page, and draws it once more with its names. */
async function drawsTheSame(html: string, frames: readonly string[]): Promise<string> {
  const { foundation, sheet = '' } = await read('page', html)
  const pictures = (html: string, on?: string) => drawn(html, on, async page => {
    const all = []
    for (const frame of frames) { await page.see(frameOf(frame)); all.push(await page.pixels()) }
    return all
  })
  const [was, is] = [await pictures(html), await pictures(sheet, foundation)]
  frames.forEach((frame, i) => {
    const a = was[i]!, b = is[i]!
    assert.deepEqual([b.width, b.height], [a.width, a.height], frame)
    const far = a.data.findIndex((v, k) => Math.abs(v - b.data[k]!) > UNSEEN), at = Math.floor(far / a.channels)
    assert.equal(far, -1, `${frame}: another colour at ${at % a.width}, ${Math.floor(at / a.width)}`)
  })
  return foundation
}

test('a page draws the same picture with names in the place of its values', PATIENT, async () => {
  await drawsTheSame(BREAD, ['390', '1440', '1440 dark'])
})

test('a page whose lengths grow between the same two screens is the same on all of them', PATIENT, async () => {
  const foundation = await drawsTheSame(`<!doctype html><style>
body { margin: 0; background: #fff; color: #222; font: clamp(16px, 14px + .5vw, 20px)/1.5 sans-serif }
main { padding: 0 clamp(1rem, calc(10px + 1.5vw), 1.75rem) } h1 { font-size: clamp(32px, 6vw + 8px, 80px) }
</style><main><h1>Open at seven</h1><p>What is baked by nine is sold by noon, and there is no second batch.</p></main>`, ['390', '700', '1100', '1440'])
  const screen = decided(foundation).values.get('screen')?.light
  assert.deepEqual(screen, { kind: 'number', unit: 'px', narrow: 400, wide: 1200 })
})

test('a size that steps is the same on both screens beside one that grows further than these', PATIENT, async () => {
  await drawsTheSame(`<!doctype html><style>
body { margin: 0; background: #fff; color: #222; font: 16px/1.5 sans-serif } h1 { font-size: clamp(36px, 20px + 4vw, 78px) }
.lead { font-size: 18px } @media (min-width: 700px) { .lead { font-size: 20px } }
</style><h1>Open at seven</h1><p class="lead">What is baked by nine is sold by noon.</p><p>There is no second batch.</p>`, ['390', '1440'])
})

test('a size that steps once grows, one that steps twice stays, and both are told', PATIENT, async () => {
  const html = `<!doctype html><style>
body { margin: 0; font: 16px/1.5 sans-serif } h1 { font-size: 56px } h2 { font-size: 30px }
@media (max-width: 899px) { h1 { font-size: 36px } h2 { font-size: 24px } }
@media (max-width: 599px) { h2 { font-size: 20px } }
</style><h1>Open at seven</h1><p>What is baked by nine is sold by noon.</p><h2>This week</h2>`
  const { foundation, sheet = '', lost } = await read('page', html), title = decided(foundation).values.get('title.size')?.light
  assert.deepEqual(title, { kind: 'number', unit: 'px', narrow: 36, wide: 56 })
  const sizes = (html: string, on?: string) => drawn(html, on, async page => {
    const all = []
    for (const frame of ['390', '700', '1440']) { await page.see(frameOf(frame)); all.push(await page.run(() => ['h1', 'h2'].map(tag => getComputedStyle(document.querySelector(tag)!).fontSize))) }
    return all
  })
  const [narrow, [grown, stays] = [], wide] = await sizes(sheet, foundation), was = await sizes(html)
  assert.deepEqual([narrow, stays, wide], [was[0], was[1]?.[1], was[2]])
  assert.ok(grown !== undefined && parseFloat(grown) > 36 && parseFloat(grown) < 56, grown)
  assert.ok(lost.some(l => l.what === 'title.size' && l.say.includes('900px')) && lost.some(l => l.what.includes('24px') && l.outcome === 'frozen'), JSON.stringify(lost))
})

test('a value that only one screen has stays in the sheet, and is told also where the picture is the same', PATIENT, async () => {
  const html = `<!doctype html><style>
:root { --paper: #ffffff; --ink: #222222 } body { margin: 0; background: var(--paper); color: var(--ink); font: 16px/1.5 sans-serif }
@media (prefers-color-scheme: dark) { :root { --paper: #111111; --ink: #eeeeee } @media (max-width: 500px) { :root { --paper: #203040 } } }
</style><h1>Open at seven</h1><p>What is baked by nine is sold by noon.</p>`, screens = ['390', '1440', '1440 dark', '390 dark']
  await drawsTheSame(html, screens)
  const { say, lost } = await read('page', html), held = say.find(line => line.includes('drawn again'))
  assert.ok(lost.some(l => l.outcome === 'frozen' && l.what.includes('--paper')), JSON.stringify(lost))
  assert.ok(held?.endsWith('It is the same picture.') && screens.every(at => held.includes(at)), held)
})

test('a page is the same only where it was drawn again and is as tall as it was', () => {
  const drawn = (at: string, height: number, grey: number, below = grey): Shown => ({ at, height, pixels: { width: 1, height: 3, channels: 3, data: new Uint8Array(9).fill(grey).fill(below, 3, 6) } }), was = [drawn('390', 3, 255), drawn('390 dark', 20_000, 0)]
  const told = (...now: Shown[]) => heldAgainst(was, now).far, far = (...now: Shown[]) => told(...now).flatMap(({ what }) => what)
  assert.deepEqual(far(...was), [])
  assert.deepEqual(far(drawn('390', 3, 200), drawn('390 dark', 20_000, 0)), ['the picture at 390'])
  // Only its second row is another one.
  assert.match(told(drawn('390', 3, 255, 200), drawn('390 dark', 20_000, 0))[0]?.say ?? '', /\b1px and 2px\b/)
  // A picture ends after 16,000px, and one line more is below it.
  assert.deepEqual(far(drawn('390', 3, 255), drawn('390 dark', 20_024, 0)), ['the page at 390 dark'])
  assert.throws(() => far(drawn('390', 3, 255)), /390 dark/)
})

test('another value in the foundation is another page', PATIENT, async () => {
  const { foundation, sheet = '' } = await read('page', BREAD)
  const other = (line: RegExp, value: string) => { assert.match(foundation, line); return foundation.replace(line, value) }
  const worn = (on: string) => drawn(sheet, on, async page => {
    await page.see(frameOf('1440'))
    return page.run(() => {
      const of = (selector: string, property: string) => getComputedStyle(document.querySelector(selector)!).getPropertyValue(property)
      const pen = new OffscreenCanvas(1, 1).getContext('2d')!
      /** As a screen shows it. The same colour can be written in several ways. */
      const shown = (colour: string) => { pen.fillStyle = colour; pen.fillRect(0, 0, 1, 1); return [...pen.getImageData(0, 0, 1, 1).data].join(' ') }
      return { title: of('h1', 'font-size'), buy: shown(of('.buy', 'background-color')), loaf: shown(of('ellipse', 'fill')), top: of('main', 'padding-top'), side: of('main', 'padding-left') }
    })
  })
  assert.deepEqual(await worn(other(/title\.size += .*/, 'title.size = 50px')), { ...await worn(foundation), title: '50px' })
  // The colour of the button and of the loaves is one decision. The room is made of the space at the side.
  assert.deepEqual(await worn(other(/#b5713a/, '#336699')), { ...await worn(foundation), buy: '51 102 153 255', loaf: '51 102 153 255' })
  assert.deepEqual(await worn(other(/16px\.\.24px/, '30px')), { ...await worn(foundation), top: '90px', side: '30px' })
})

test('names say what a value is for only where the page shows it', PATIENT, async () => {
  const { foundation } = await read('page', BREAD), { values } = decided(foundation)
  const is = (name: string) => { const light = values.get(name)?.light; return light?.kind === 'number' ? `${light.narrow} ${light.wide} ${light.unit}` : light?.kind }
  assert.deepEqual(['paper', 'ink', 'accent', 'rule', 'text.face'].map(is), ['colour', 'colour', 'colour', 'colour', 'face'])
  assert.deepEqual(['title.size', 'lead.size', 'text.size', 'note.size', 'title.lead', 'text.lead'].map(is), ['40 64 px', '18 21 px', '17 17 px', '14 14 px', '1.05 1.05 ', '1.6 1.6 '])
  // Words over a gradient stand on no paper, and one word is no title.
  const poster = await read('page', '<style>body{margin:0;height:100vh;background:linear-gradient(#123,#e85)}p{color:#fff}</style><p>Open late</p>')
  const plain = decided(poster.foundation).values
  assert.deepEqual(['paper', 'ink', 'accent', 'title.size'].filter(name => plain.has(name)), [])
  assert.ok(plain.size >= 3)
})

test('what nobody can see gets no shared name', PATIENT, async () => {
  // Most of its borders only take up their room, and its movements are switched off.
  const { foundation } = await read('page', `<!doctype html><style>
:root { --clear: transparent } * { transition-duration: .01ms !important }
body { margin: 0; background: #fff; color: #222; font: 16px/1.5 sans-serif }
button { border: 1px solid var(--clear); transition: background .2s } .field { border: 1px solid #b9b2a6 }
</style><h1>Open at seven</h1><p class="field">What is baked by nine is sold by noon.</p><button>Rye</button> <button>Wheat</button> <button>Spelt</button>`)
  const { values } = decided(foundation), is = (name: string) => { const light = values.get(name)?.light; return light && textOf(light) }
  assert.deepEqual(['rule', 'clear', 'quick'].map(is), ['#b9b2a6', 'alpha(#000000, 0%)', '200ms'])
})

test('what a class or an attribute of the page itself decides is in the foundation, and its other states are told', PATIENT, async () => {
  const html = `<!doctype html><html data-theme="light" data-density="normal" style="--scale: 1"><style>
:root { --ink: #eeeeee; --paper: #101418; --gap: 8px } :root[data-theme="light"] { --ink: #222222; --paper: #ffffff }
:root[data-density] { --gap: calc(16px * var(--scale, 1)) } :root[data-density="small"] { --gap: 4px }
.night { --ink: #ffffff; --paper: #222222; background: var(--paper); color: var(--ink) }
body { margin: 0; background: var(--paper); color: var(--ink); font: 16px/1.5 sans-serif } main { padding: var(--gap) }
</style><main><h1>Open at seven</h1><p>What is baked by nine is sold by noon.</p><p class="night">There is no second batch.</p></main></html>`
  const { values } = decided(await drawsTheSame(html, ['390', '1440'])), { lost } = await read('page', html)
  assert.deepEqual(['ink', 'paper', 'gap'].map(name => { const light = values.get(name)?.light; return light && textOf(light) }), ['#222222', '#ffffff', '16px'])
  const told = (outcome: string) => lost.filter(l => l.outcome === outcome).map(l => l.what).join('\n')
  for (const rule of ['.night', '[data-density="small"]']) assert.ok(told('frozen').includes(rule), told('frozen'))
  for (const name of ['--ink', '--paper', '--gap']) assert.ok(told('dropped').includes(name), told('dropped'))
})

test('a page brings the names along that something wears, and the others stay in its sheet', PATIENT, async () => {
  const raw = Array.from({ length: 12 }, (_, i) => `--raw-${i + 1}: hsl(${i * 30} 60% 40%)`)
  const { foundation, sheet = '', lost } = await read('page', `<!doctype html><style>
:root { ${raw.join('; ')}; --deep: var(--raw-3); --step: 4px; --gap: calc(var(--step) * 4); --night: #14264a }
body { margin: 0; background: #f2f4ef; color: #14264a; font: 16px/1.5 sans-serif } main { padding: var(--gap) }
</style><main><h1>Open at seven</h1><p>What is baked by nine is sold by noon, and there is no second batch.</p></main>`)
  // The page writes out what its night is, so that is worn.
  const { values } = decided(foundation), names = [...values.keys()]
  assert.ok(['step', 'gap', 'ink'].every(name => values.has(name)), foundation)
  assert.deepEqual(names.filter(name => /^(?:raw|deep)/.test(name)), [])
  assert.ok(raw.every(one => sheet.includes(one)) && lost.some(l => l.outcome === 'frozen' && l.what.includes('--raw-* 12')), JSON.stringify(lost))
})

test('a page that has shared names already keeps them for what they were', PATIENT, async () => {
  // Its words are light, and its ink is the ground.
  const { values } = decided(await drawsTheSame(`<!doctype html><style>
:root { --ink: #14264a; --flour: #f2f4ef; --gap: 40px }
body { margin: 0; background: var(--ink); color: var(--flour); font: 16px/1.5 sans-serif } main { padding: 0 var(--gap) }
</style><main><h1>Open at seven</h1><p>What is baked by nine is sold by noon, and there is no second batch.</p></main>`, ['390', '1440'])), is = (name: string) => { const light = values.get(name)?.light; return light && textOf(light) }
  assert.deepEqual(['ink', 'flour', 'gap', 'paper', 'edge'].map(is), ['#14264a', '#f2f4ef', '40px', undefined, undefined])
})

/** The page below shows that its crust is an accent, and nothing on it takes 160ms. */
const SHOP = `foundation shop
screen = 360px..1200px
colour
  paper    = #fbf8f1 | dark: #1d1712
  ink      = #2e2419 | dark: #efe6d6
  ink.soft = alpha(ink, 70%)
  crust    = #8a5226
type
  text.face  = "Georgia", serif
  title.face = own("Times New Roman", serif)
  text.lead  = 1.6
scale
  text.size  = 16px..18px
  title.size = text.size * 3.2
space
  gap = 24px..40px
shape
  tilt = -2deg
motion
  quick = 160ms
`

test('a page that went out from here, and a site that wears it, come back with the names and values that they stand on', PATIENT, async () => {
  const shop = decided(SHOP), html = `<style>body { line-height: var(--text-lead) } main { padding: var(--gap) } h1 { font-size: var(--title-size); font-family: var(--title-face) } .lead { color: var(--ink-soft) } .ribbon { height: 9px; background: #8a5226 }
button { rotate: var(--tilt); padding: 12px 28px; background: var(--crust); color: var(--paper) }</style>
<main><h1>Open at seven</h1><p class="lead">What is baked by nine is sold by noon.</p><p>There is no second batch.</p><button>Order a loaf</button><div class="ribbon"></div></main>`
  const page = compose({ html, css: toCss(shop.read, shop.values) + ground(shop.values), lang: 'en', parts: [], assets: new Map() }).leaving('')
  const site = `<!doctype html><html lang="en"><head><style>${groundCss(shop)}</style><style>${foundationCss(shop, []).css}</style></head><body>${html}</body></html>`
  const plain = (values: Values) => Object.fromEntries([...values].map(([name, { light, dark }]) => [name, `${textOf(light)}${dark ? ` | dark: ${textOf(dark)}` : ''}`]))
  for (const went of [page, site]) {
    const foundation = await drawsTheSame(went, ['390', '1440', '1440 dark'])
    assert.deepEqual(plain(decided(foundation).values), plain(shop.values))
  }
})

test('a font that a page from here has levelled is levelled again, and every other one keeps its own measures', PATIENT, async () => {
  const font = { family: 'Inter', weight: '400', italic: false, stretch: undefined, level: { hangul: 0, capital: 0.7, middle: 0.35 }, data: letterless() }, fonts = [font, { ...font, family: 'Fraunces', level: undefined }]
  const html = '<style>h1 { font-family: Inter, sans-serif } p { font-family: Fraunces, serif }</style><h1>Open at seven</h1><p>What is baked by nine is sold by noon, and there is no second batch.</p>'
  const { foundation } = await read('page', compose({ html, css: '', lang: 'en', parts: [], assets: new Map() }).leaving(fonts.map(f => face(f, f.data)).join('\n'))), { values } = decided(foundation)
  assert.deepEqual(['title.face', 'text.face'].map(name => { const light = values.get(name)?.light; return light && textOf(light) }), ['"Inter", sans-serif', 'own("Fraunces", serif)'])
})

test('a release that one element wears alone is not the foundation of the page', () => {
  const { css } = foundationCss(decided(SHOP), []), ours = (body: string) => { const page = `<!doctype html><style>${css}</style>${body}`; return statementsOf(regionsOf(pageOf(page), page)).filter(isOurs).map(s => s.declaration.property) }
  assert.deepEqual(ours('<main data-wear="shop">Open at seven</main>'), [])
  for (const body of ['<main>Open at seven</main>', '<main data-wear="cellar">Open at seven</main>']) assert.ok(ours(body).includes('--paper'), body)
})

test('what a page keeps to itself is told, and a reason beside a value goes with it', PATIENT, async () => {
  const { foundation, lost } = await read('page', BREAD), told = lost.map(l => l.what).join('\n')
  for (const what of ['--crust is accent', '--pen', 'inset 0 0 0 2px #8a5226', '60ch', 'https://example.invalid/shared.css', 'script', 'onclick', 'flour']) assert.ok(told.includes(what), `${what} is not in\n${told}`)
  assert.deepEqual(decided(foundation).read.definitions.flatMap(d => (d.because === undefined ? [] : [[d.name, d.because]])), [['accent', 'the crust sells it']])
  assert.ok(!told.includes('sells it'), told)
  // The margin of printed paper is no step of an animation.
  assert.match(lost.find(l => l.what === 'steps of animations')?.say ?? '', /^1\b/)
})

const TOKENS = `:where(html) {
  --ink: #1b1a17; --paper: #fdfaf3;
  --soft: rgb(from var(--ink) r g b / 70%);
  --brand: #c0392b; --loud: oklch(0.505 0.213 27.518);
  --pressed: color-mix(in srgb, var(--brand) 80%, black);
  --space: 8px;
  --space-3: calc(var(--space) * 3 + 4px);
  --text: 1.0625rem; --ratio: 1.25; --title: calc(var(--text) * var(--ratio) * var(--ratio));
  --radiusLarge: 18px;
  --deep: 0 1px 2px #0002, 0 12px 32px #0003;
  --size: var(--from-elsewhere);
}
[data-theme="dark"] { --ink: #f3efe6; --paper: #17150f }
@media (min-width: 900px) { :where(html) { --space: 10px } }
.card { --pad: 12px; padding: var(--pad) }`

test('custom properties keep how they are made of each other', PATIENT, async () => {
  const { foundation, lost } = await read('css', TOKENS), { values } = decided(foundation)
  const light = (name: string, from = values) => from.get(name)?.light, px = (narrow: number, wide = narrow) => ({ kind: 'number', unit: 'px', narrow, wide })
  assert.deepEqual([light('space'), light('space-3'), light('title'), light('radius-large')], [px(8, 10), px(28, 34), px(26.5625), px(18)])
  const other = decided(foundation.replace('#f3efe6', '#ffffff').replace('8px..10px', '20px').replace('1.25', '1')).values, soft = other.get('soft')?.dark
  assert.deepEqual([light('space-3', other), light('title', other)], [px(64), px(17)])
  assert.ok(soft?.kind === 'colour')
  assert.deepEqual([toHex({ ...soft.colour, a: 1 }), soft.colour.a], ['#ffffff', 0.7])
  // CSS mixes these two in another way than a foundation does, so the colour itself stands there.
  const pressed = light('pressed')
  assert.equal(pressed?.kind === 'colour' && toHex(pressed.colour), '#9a2e22')
  // sRGB has no room for this one. A browser stops each channel at its end, and does not make the colour paler.
  const loud = light('loud')
  assert.equal(loud?.kind === 'colour' && toHex(loud.colour), '#c10007')
  const told = lost.map(l => l.what).join('\n')
  for (const what of ['--deep', '--size', '--from-elsewhere', '.card', '[data-theme="dark"]', 'loud']) assert.ok(told.includes(what), `${what} is not in\n${told}`)
})

test('what cannot be read is refused, and the next one is read', PATIENT, async t => {
  const { hello, ask, told, kept } = await start(t)
  await hello()
  const all = [['page', Buffer.from([0xff, 0xfe, 0x41])], ['page', Buffer.from('<p>Only words')], ['page', Buffer.from('<style>:root { --ink: #222 }</style><p>Only words')], ['css', Buffer.from('p { color: red }')]] as const
  for (const [from, bytes] of all) {
    const answer = await ask({ ask: 'lift', from, bytes: await kept.put(bytes), name: 'bread', lang: 'en' })
    assert.ok('no' in answer && answer.no.why === 'unreadable', JSON.stringify(answer))
  }
  // Nearly every page that a script makes looks like this before it runs. What it asks for is what has to be put into it.
  const shell = await ask({ ask: 'lift', from: 'page', bytes: await kept.put(Buffer.from('<link rel="stylesheet" href="/site.css"><div id="root"></div><script src="/app.js"></script>')), name: 'bread', lang: 'en' })
  assert.ok('no' in shell && shell.no.why === 'unreadable' && shell.no.say.join('\n').includes('/site.css'), JSON.stringify(shell))
  const { foundation = '', sheet } = await told({ ask: 'lift', from: 'css', bytes: await kept.put(Buffer.from(':root { --ink: #222 }')), name: 'bread', lang: 'en' })
  assert.deepEqual([[...decided(foundation).values.keys()], sheet], [['ink'], undefined])
})
