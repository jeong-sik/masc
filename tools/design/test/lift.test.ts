// A foundation read off something that was made elsewhere.
import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { toHex } from '../src/colour.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { lift } from '../src/lift/lift.ts'
import { decided } from './decided.ts'
import { browser as program, drawing, start } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }
let eyes: Browser
before(async () => { if (program) eyes = await startBrowser(program) })
after(() => eyes?.close())

const read = async (from: 'css', text: string) => { const { foundation = '', ...more } = await lift(from, Buffer.from(text), 'bread', 'en', eyes); return { foundation, ...more } }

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
  const all = [['css', Buffer.from([0xff, 0xfe, 0x41]), 'unreadable'], ['css', Buffer.from('p { color: red }'), 'unreadable'], ['page', Buffer.from('<p>Only words'), 'bad_question']] as const
  for (const [from, bytes, why] of all) {
    const answer = await ask({ ask: 'lift', from, bytes: await kept.put(bytes), name: 'bread', lang: 'en' })
    assert.ok('no' in answer && answer.no.why === why, JSON.stringify(answer))
  }
  const { foundation = '', sheet } = await told({ ask: 'lift', from: 'css', bytes: await kept.put(Buffer.from(':root { --ink: #222 }')), name: 'bread', lang: 'en' })
  assert.deepEqual([[...decided(foundation).values.keys()], sheet], [['ink'], undefined])
})
