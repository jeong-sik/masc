// A foundation read off design tokens: those of others, and those that went out
// from here.
import assert from 'node:assert/strict'
import { after, before, test } from 'node:test'
import { tokens } from '../src/carry/tokens.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { Refusal } from '../src/expression.ts'
import { type From, lift } from '../src/lift/lift.ts'
import { textOf } from '../src/lift/value.ts'
import type { Settled } from '../src/values.ts'
import { decided } from './decided.ts'
import { browser as program, drawing } from './program.ts'

const PATIENT = { ...drawing, timeout: 300_000 }
let eyes: Browser
before(async () => { if (program) eyes = await startBrowser(program) })
after(() => eyes?.close())

const read = async (from: From, source: string | object) => {
  const { foundation = '', lost } = await lift(from, Buffer.from(typeof source === 'string' ? source : JSON.stringify(source)), 'clay', eyes)
  return { foundation, lost }
}
const said = (is: Settled | undefined) => is && `${textOf(is.light)}${is.dark ? ` | dark: ${textOf(is.dark)}` : ''}`
const told = (lost: readonly { readonly what: string }[]) => lost.map(l => l.what).join('\n')

const CLAY = `foundation clay "a kiln in October"
screen = 360px..1200px
colour
  paper      = #f7f0e6 | dark: #171614  because the white of the porcelain
  ink        = #2a211b | dark: #efe6d8
  ink.soft   = alpha(ink, 70%)
  rule       = mix(ink, paper, 82%)
  glaze      = clear(oklch(0.46 0.13 262), paper, 4.5)  because the blue of the glaze
  accent     = glaze
type
  title.face   = "Gowun Batang", serif
  text.face    = title.face
  title.weight = 700
  title.track  = -0.02em
scale
  text.size  = 16px..18px
  title.size = text.size * 3.2  because the title is read first
  lead.size  = text.size * (1.1..1.3)
space
  gap      = 24px
  card.pad = gap - 4px
  measure  = 34em
shape
  lift        = 2px
  card.shadow = shadow(0, lift, 8px, alpha(ink, 12%))
  tilt        = -2deg
motion
  quick = 160ms
  slow  = quick * 3
  ease  = curve(0.2, 0, 0, 1)
keep contrast(ink, paper) >= 7  because it is read by candlelight
`

test('tokens that went out come back as the foundation that they were', PATIENT, async () => {
  const whole = (text: string) => { const { read: { about, definitions, promises } } = decided(text); return { about, lines: [...definitions, ...promises].map(({ line: _, ...said }) => said) } }
  const { light, dark = '' } = tokens(decided(CLAY)), theme = { type: 'modifier', name: 'theme', contexts: { light: [JSON.parse(light)], dark: [JSON.parse(dark)] }, default: 'light' }
  for (const source of [light, { version: '2025.10', resolutionOrder: [theme] }]) {
    const { foundation, lost } = await read('tokens', source)
    assert.deepEqual(whole(foundation), whole(CLAY))
    assert.deepEqual(lost, [])
  }
})

test('what another tool has changed in our tokens holds', PATIENT, async () => {
  const file = JSON.parse(tokens(decided(CLAY)).light)
  file.colour.ink.$value = { colorSpace: 'srgb', components: [0, 0, 0] }
  file.scale['text-size'].$value.value = 20
  const { foundation, lost } = await read('tokens', file), { values } = decided(foundation)
  assert.deepEqual(['ink', 'text.size', 'title.size'].map(name => said(values.get(name))), ['#000000 | dark: #efe6d8', '20px', '51.2px..57.6px'])
  // What was made of them was not changed, and is no longer made of them.
  assert.match(told(lost), /text\.size/)
  for (const name of ['ink.soft', 'title.size', 'card.shadow']) assert.ok(lost.some(l => l.outcome === 'frozen' && l.what.includes(name)), `${name} is not in\n${told(lost)}`)
  // Of a colour that is gone nothing can be promised.
  delete file.colour.paper
  const less = await read('tokens', file)
  assert.deepEqual(decided(less.foundation).read.promises, [])
  assert.match(told(less.lost), /keep contrast\(ink, paper\) >= 7/)
})

const srgb = (r: number, g: number, b: number) => ({ colorSpace: 'srgb', components: [r / 255, g / 255, b / 255] })
const HOUSE = {
  $defs: {
    base: {
      brand: { $type: 'color', $root: { $value: srgb(181, 113, 58), $description: 'the crust' }, deep: { $value: { colorSpace: 'oklch', components: [0.49, 0.095, 56] } } },
      size: { $type: 'dimension', step: { $value: { value: 1.5, unit: 'rem' } } },
      Title: { $type: 'typography', $value: { fontFamily: ['Georgia', 'serif'], fontSize: '{size.step}', fontWeight: 'bold', letterSpacing: { value: 0, unit: 'px' }, lineHeight: 1.1 } },
      button: { ground: { $value: '{brand.$root}' }, corner: { $type: 'dimension', $value: { $ref: '#/size/step/$value' } }, shade: { $type: 'shadow', $value: { color: '{brand.deep}', offsetX: { value: 0, unit: 'px' }, offsetY: { value: 2, unit: 'px' }, blur: { value: 8, unit: 'px' }, spread: { value: 0, unit: 'px' } } } },
      alarm: { $extends: '{button}', ground: { $type: 'color', $value: srgb(192, 57, 43) } },
      sky: { $type: 'gradient', $value: [{ color: '{brand.deep}', position: 0 }, { color: '{brand.$root}', position: 1 }] },
      lost: { $value: '{elsewhere.blue}' }, round: { $type: 'color', $value: '{about}' }, about: { $type: 'color', $value: '{round}' },
    },
    night: { brand: { $type: 'color', $root: { $value: srgb(217, 164, 107) } } },
  },
  resolutionOrder: [{ $ref: '#/$defs/base' }, { type: 'modifier', name: 'theme', contexts: { light: [], dark: [{ $ref: '#/$defs/night' }], contrast: [] }, default: 'light' }],
}

test('tokens stay made of each other, and what no line can hold is told', PATIENT, async () => {
  const { foundation, lost } = await read('tokens', HOUSE), { values, read: { definitions } } = decided(foundation), light = (name: string, from = values) => said(from.get(name))
  assert.deepEqual([light('brand'), light('button.ground'), light('alarm.ground')], ['#b5713a | dark: #d9a46b', '#b5713a | dark: #d9a46b', '#c0392b'])
  assert.deepEqual(['title.face', 'title.size', 'title.weight', 'title.lead', 'button.corner', 'alarm.corner'].map(name => light(name)), ['"Georgia", serif', '24px', '700', '1.1', '24px', '24px'])
  assert.equal(definitions.find(d => d.name === 'brand')?.because, 'the crust')
  const other = decided(foundation.replace('#b5713a', '#336699').replace(/(size\.step += ).*/, '$130px').replace(/(brand\.deep += ).*/, '$1#000000')).values
  assert.deepEqual([light('button.ground', other), light('title.size', other), light('button.corner', other), light('alarm.shade', other)], ['#336699 | dark: #d9a46b', '30px', '30px', 'shadow(0px, 2px, 8px, #000000)'])
  for (const what of ['sky', 'lost', 'elsewhere.blue', 'round', 'about', 'theme: contrast', 'size.step']) assert.ok(told(lost).includes(what), `${what} is not in\n${told(lost)}`)
})

test('a space that somebody left beside a value changes nothing', PATIENT, async () => {
  const shadow = (offsetX: string, offsetY: string, blur: string, color: string) => ({ $type: 'shadow', $value: { offsetX, offsetY, blur, spread: '0px', color } })
  const { foundation } = await read('tokens', { ink: { $type: 'color', $value: ' #222222 ' }, lift: { $type: 'dimension', $value: '2px ' }, card: shadow(' 0px', '{lift}', '8px ', '{ink}'), pit: shadow('0px', '2px ', '4px', ' rgba(0, 0, 0, 0.2)') })
  assert.match(foundation, /^ +card += shadow\(0px, lift, 8px, ink\)$/m)
  assert.match(foundation, /^ +pit += shadow\(0px, 2px, 4px, alpha\(#000000, 20%\)\)$/m)
})

test('a file without a token that can be read is refused, and says what to do', PATIENT, async () => {
  const why = (source: string | object) => read('tokens', source).then(() => 'it was read', problem => { if (problem instanceof Refusal) return problem.message; throw problem })
  assert.match(await why({ ink: { type: 'color', value: '#222' } }), /\$value/)
  assert.match(await why({ resolutionOrder: [{ $ref: 'light.json' }] }), /light\.json/)
  assert.match(await why({ ink: { $value: '{core.black}' } }), /not in this file/)
  assert.match(await why('ink: "#222"'), /JSON/)
})
