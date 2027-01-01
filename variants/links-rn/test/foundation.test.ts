import assert from 'node:assert/strict'
import { test } from 'node:test'
import { contrast, fromHex, toHex } from '../src/colour.ts'
import { compose } from '../src/compose.ts'
import { write } from '../src/cross.ts'
import { toCss } from '../src/css.ts'
import { needs, type Order, readFoundation } from '../src/foundation.ts'
import { ground } from '../src/ground.ts'
import { unnamed, unused } from '../src/names.ts'
import { colourNames } from '../src/native/colour-names.ts'
import { Said } from '../src/native/react-native/code.ts'
import { theming } from '../src/native/react-native/theme.ts'
import { at } from '../src/outline.ts'
import { screenOf, settle } from '../src/values.ts'
import { orderOf } from '../src/order.ts'

const clay = `
foundation october-clay "이천의 두 사람이 백자와 분청을 만드는 공방"
screen = 390px..1440px
colour
  paper      = oklch(0.96 0.004 174) | dark: oklch(0.2 0.01 50)  because 백자의 흰색. 누런 종이색이 아니다
  ink        = oklch(0.23 0.01 50)   | dark: oklch(0.93 0.005 174)
  ink.soft   = mix(ink, paper, 35%)
  glaze      = oklch(0.46 0.13 262)                              because 색은 청화 하나만 쓴다
type
  text.face  = "IBM Plex Sans KR", sans-serif
scale
  text.size  = 16px..18px
  title.size = text.size * (2.4..3.6)                            because 넓은 화면에서 더 크게 벌어진다
  track      = -0.02em
keep contrast(ink, paper) >= 7
keep area(glaze) <= 4%                                         because 청화는 아껴 쓴다
keep line in 28..42
`

function settled(source: string) {
  const read = readFoundation(source)
  assert.ok(read.ok, JSON.stringify(read))
  const order: Order = orderOf(needs(read.value))
  assert.equal(order.kind, 'ordered')
  const settled = settle(read.value, order.kind === 'ordered' ? order.names : [])
  assert.ok(settled.ok, JSON.stringify(settled))
  return { foundation: settled.value.read, values: settled.value.values }
}

test('a value follows the names it is made of, at each end of the screen', () => {
  const { values } = settled(clay)
  const title = values.get('title.size')!.light
  assert.deepEqual(title, { kind: 'number', unit: 'px', narrow: 16 * 2.4, wide: 18 * 3.6 })
  assert.deepEqual(values.get('track')!.light, { kind: 'number', unit: 'em', narrow: -0.02, wide: -0.02 })
})

test('a colour mixed from colours that change in the dark changes with them', () => {
  const { values } = settled(clay)
  const soft = values.get('ink.soft')!
  assert.ok(soft.dark?.kind === 'colour' && soft.light.kind === 'colour')
  assert.ok(soft.light.colour.l < 0.6 && soft.dark.colour.l > 0.6)
  assert.equal(values.get('glaze')!.dark, undefined)
})

test('the custom properties reach the narrow and wide values at the two ends of the screen', () => {
  const { foundation, values } = settled(clay)
  const css = toCss(foundation, values)
  const at = (width: number) => {
    const [, low, start, from, gains, over, high] = /--text-size: clamp\((.+?)px, (.+?)px \+ \(100vw - (.+?)px\) \* (.+?) \/ (.+?), (.+?)px\)/.exec(css)!.map(Number)
    return Math.min(high!, Math.max(low!, start! + ((width - from!) * gains!) / over!))
  }
  assert.deepEqual([320, 390, 915, 1440, 3000].map(at), [16, 16, 17, 18, 18])
  assert.match(css, /@media \(prefers-color-scheme: dark\)/)
})

test('a design for one size has one width, and no length that grows', () => {
  for (const screen of ['1123px..1123px', '1123px']) {
    const { foundation, values } = settled(`foundation a\nscreen = ${screen}\nscale\n  title.size = 345px`), title = values.get('title.size')!.light
    assert.match(toCss(foundation, values), /--screen: 1123px;/)
    assert.ok(title.kind === 'number')
    assert.equal(at(title, screenOf(values), 1123), 345)
  }
  const wrong = (source: string, names: readonly string[]) => { const read = readFoundation(source); assert.ok(read.ok); const values = settle(read.value, names); return values.ok ? [] : values.problems.map(p => p.line) }
  // What is made of a length that grows has nothing to mend of its own.
  assert.deepEqual(wrong('foundation a\nscreen = 1123px\nscale\n  text.size = 16px..18px\n  title.size = text.size * 3\nshape\n  lift = shadow(0, (2px..4px), 8px, #000000)', ['screen', 'text.size', 'title.size', 'lift']), [4, 7])
  assert.deepEqual(wrong('foundation a\nscreen = 1440px..390px', ['screen']), [2])
})

test('reasons and promises are kept as they were written', () => {
  const { foundation } = settled(clay)
  assert.equal(foundation.definitions.find(d => d.name === 'paper')!.because, '백자의 흰색. 누런 종이색이 아니다')
  const [reading, glaze, line] = foundation.promises
  assert.deepEqual([reading!.measure, reading!.of, reading!.low, reading!.high], ['contrast', ['ink', 'paper'], 7, Infinity])
  assert.deepEqual([glaze!.of, glaze!.high, glaze!.unit, glaze!.because], [['glaze'], 4, '%', '청화는 아껴 쓴다'])
  assert.deepEqual([line!.low, line!.high], [28, 42])
})

test('every name that is wrong is told with the number of its line', () => {
  const read = readFoundation('foundation a\nspace\nx = 3furlong\ny = 4px\ny = 5px\nkeep beauty >= 9\nz = 1px + oklch(1 0 0)\nq = curve(2, 0, -1, 1)\nkeep smallest >= 0.8em')
  assert.ok(!read.ok)
  assert.deepEqual(read.problems.map(p => p.line), [3, 5, 8])
  // A font without quotes stands under its heading alone, or a colour that does not exist would be one. A list takes no names of lines.
  const fonts = readFoundation('foundation a\ncolour\npaper = White\nink = Black, white\ntype\nt = title.face, serif\nu = "Pretendard", title.face\nv = Pretendard,\nw = Pretendard\nx = own(title.face)')
  assert.ok(!fonts.ok)
  assert.deepEqual(fonts.problems.map(p => p.line), [3, 4, 6, 7, 8, 10])
  // A browser drops a shadow with such a blur, and has no number that changes with the screen.
  const mixed = readFoundation('foundation a\nspace\nz = 1px + oklch(1 0 0)\nw = 2px * 3px\nv = 1 / 0\nu = 1.8..1.4\nt = shadow(0px, 4px, -8px, #000000)\ns = alpha(#000000, -20%)\nkeep contrast(s, r) >= 7')
  assert.ok(mixed.ok)
  const values = settle(mixed.value, ['z', 'w', 'v', 'u', 't', 's'])
  assert.ok(!values.ok)
  assert.deepEqual(values.problems.map(p => p.line), [3, 4, 5, 6, 7, 8])
})

test('a promise that nothing can measure stops nothing, and goes wherever its foundation goes', () => {
  const { foundation } = settled(`foundation a
colour
  ink = #222222
  paper = #ffffff
keep sizes <= 5
keep smallest text >= 14px because 어르신이 읽는다
keep line in 42..28
keep sizes <= 4
keep contrast(ink, glaze) >= 7 because 간판은 길 건너에서 읽는다
keep contrast(ink, paper) >= 7`)
  assert.deepEqual([foundation.promises.map(p => p.line), foundation.unmeasurable.map(p => p.line)], [[5, 10], [6, 7, 8, 9]])
  const again = settled(write(foundation)).foundation
  assert.deepEqual(again.promises.map(p => p.text), foundation.promises.map(p => p.text))
  assert.deepEqual(again.unmeasurable.map(p => p.text), foundation.unmeasurable.map(p => p.text))
})

test('a promise that cannot be read is told with the one that it can only have meant', () => {
  const nearest = (promise: string) => {
    const read = readFoundation(`foundation a\nkeep ${promise}`)
    assert.ok(read.ok && read.value.unmeasurable.length === 1, promise)
    return /nearest is "keep (.*)"$/.exec(read.value.unmeasurable[0]!.why)?.[1]
  }
  for (const [wrong, meant] of [
    ['smallest text >= 14px', 'smallest >= 14px'], ['sizes >= 14px', 'smallest >= 14px'], ['min font-size ≥ 14px', 'smallest >= 14px'], ['contrast(ink, paper) > 4.5:1', 'contrast(ink, paper) >= 4.5'],
    ['line length in 45ch..75ch', 'line in 45..75'], ['line-height >= 1.5', 'lead >= 1.5'], ['font weights <= 3 because 셋이면 넉넉하다', 'weights <= 3'],
  ] as const) assert.equal(nearest(wrong), meant)
  // These can be meant in more than one way, or are about something that nobody measures.
  for (const wrong of ['body text >= 16px', 'sizes <= 72px', 'sizes in 14px..48px', 'smallest >= 0.8em', 'shadows <= 8px', 'line <= 600px', 'nested boxes <= 2']) assert.equal(nearest(wrong), undefined, wrong)
})

test('a foundation begins with its name, and only a comment can stand before it', () => {
  assert.ok(readFoundation('\n// 이천의 공방\nfoundation a\nspace\n  gap = 8px').ok)
  assert.ok(!readFoundation('space\n  gap = 8px\nfoundation a').ok)
})

test('fonts are listed as in CSS, in own( ) too, and one word in small letters alone is the name of a line', () => {
  const { foundation, values } = settled(`foundation a
screen = 390px..1440px
type
  serif      = "Gowun Batang", serif
  title.face = serif
  text.face  = Pretendard, 'Noto Sans KR', Source Sans 3, system-ui, Sans-Serif | dark: Noto Sans KR
  code.face  = ui-monospace, iA Writer Mono, sf mono, monospace
  note.face  = -apple-system, 돋움, sans-serif
  shop.face  = own(Noto Serif KR, serif)`)
  const listed = (name: string, dark = false) => { const { light, dark: night } = values.get(name)!, value = dark ? night : light; return value?.kind === 'face' ? value.families : undefined }
  assert.deepEqual(listed('title.face'), ['Gowun Batang', 'serif'])
  assert.deepEqual(listed('text.face'), ['Pretendard', 'Noto Sans KR', 'Source Sans 3', 'system-ui', 'sans-serif'])
  assert.deepEqual(listed('text.face', true), ['Noto Sans KR'])
  assert.deepEqual(listed('code.face'), ['ui-monospace', 'iA Writer Mono', 'sf mono', 'monospace'])
  assert.deepEqual(values.get('shop.face')!.light, { kind: 'face', families: ['Noto Serif KR', 'serif'], own: true })
  // In CSS a kind of font has no quotes, and a name with a space in it has them.
  assert.match(toCss(foundation, values), /--note-face: -apple-system, "돋움", sans-serif;/)
})

test('the name of a font cannot end the style that it is written into', () => {
  for (const name of ['Dongle\\', '</style><h1>']) assert.ok(!readFoundation(`foundation a\ntype\n  text.face = "${name}", serif`).ok, name)
})

test('two names that would be one custom property are not both taken', () => {
  const read = readFoundation('foundation a\ncolour\n  ink.soft = #333333\n  ink-soft = #cccccc\n  ink.soft = #999999')
  assert.ok(!read.ok)
  assert.deepEqual(read.problems.map(p => p.line), [4, 5])
})

test('a custom property that nothing decides is told, whatever script its name is in', () => {
  const sheet = '<style>:root { --먹: #222 } .card--wide:hover { color: var(--먹) }</style><p style="color: var(--바탕); margin: var(--wide)">'
  assert.deepEqual(unnamed(sheet, undefined), ['--바탕', '--wide'])
})

test('a name that nothing uses is told, and not one that only a part is given or that another name is made of', () => {
  const { foundation, values } = settled(`foundation a
screen = 390px..1440px
colour
  paper = #ffffff
  ink   = #222222
  rose  = #cc3355
  shade = #888888
  stain = mix(shade, ink, 50%)
type
  text.face  = "IBM Plex Sans KR", sans-serif
  title.face = "Do Hyeon", sans-serif
scale
  title.size = 40px..72px
  rule.width = 2px
keep area(stain) <= 4%`)
  const { drawn } = compose({
    html: '<style>h1 { font-size: var(--title-size) }</style><h1>빵</h1><yarn-ball tone="rose"></yarn-ball>', lang: 'ko', css: toCss(foundation, values) + ground(values),
    parts: [{ name: 'yarn-ball', html: '<i style="color: var(--{tone})">실</i>' }], assets: new Map(),
  })
  // The page stands on its paper, in its ink and in the face of its text. A promise is about the stain.
  assert.deepEqual(unused(drawn, foundation), ['title.face', 'rule.width'])
})

test('app code names only exact unambiguous colours of the rendered scheme', () => {
  const { values } = settled(`foundation ink
colour
  clay = #102030 | dark: #204060
  peach = #102032
  paper = #ffffff
  salt = #ffffff
  chalk = #ffffff
  veil = #abcdef80
`)
  for (const palette of [values, new Map([...values].reverse())]) {
    const light = colourNames(palette, false), night = colourNames(palette, true)
    assert.equal(light.get('#102030'), 'clay')
    assert.equal(light.get('#102030ff'), 'clay')
    assert.equal(light.get('#abcdef80'), 'veil')
    assert.equal(night.get('#204060'), 'clay')
    assert.equal(night.get('#102030'), undefined)
    assert.equal(night.get('#102032'), 'peach')
    const { ink } = theming(new Map(), light)
    assert.ok(ink('#102030') instanceof Said)
    // A unique near match, a tie, a different alpha and repeated exact
    // values all stay literal. Reordering the palette cannot pick a name.
    for (const colour of ['#10202f', '#102031', '#abcdef81', '#ffffff', '#ffffffff'] as const) {
      assert.equal(ink(colour), colour)
    }
  }
})

test('a colour survives the way to hex and back, and one outside the screen gives up chroma only', () => {
  for (const hex of ['#1d3d70', '#f4f0e8', '#000000', '#ffffff', '#b5532c']) assert.equal(toHex(fromHex(hex)!), hex)
  const loud = { l: 0.7, c: 0.4, h: 150, a: 1 }
  const shown = fromHex(toHex(loud))!
  assert.ok(Math.abs(shown.l - loud.l) < 0.01 && Math.abs(shown.h - loud.h) < 1.5 && shown.c < loud.c)
  assert.equal(Math.round(contrast(fromHex('#000')!, fromHex('#fff')!)), 21)
})

test('a colour that lets its ground through reads as what comes to be seen there', () => {
  const colours = 'foundation a\ncolour\n  paper = #ffffff\n  ink = #000000\n  soft = alpha(ink, 35%)\n  dark.paper = #ffffff | dark: alpha(ink, 50%)\n  words = clear(soft, paper, 4.5)\n'
  const { values } = settled(colours), colour = (name: string) => { const v = values.get(name)!.light; assert.ok(v.kind === 'colour'); return v.colour }
  // Black at 35% on white is #a6a6a6.
  assert.equal(contrast(colour('soft'), colour('paper')), contrast(fromHex('#a6a6a6')!, colour('paper')))
  assert.ok(contrast(colour('words'), colour('paper')) >= 4.5)
  // What lies below a ground, or below a patch, is written nowhere.
  const read = readFoundation(`${colours}keep contrast(soft, paper) >= 2\nkeep contrast(paper, soft) >= 2\nkeep area(soft) <= 5%\nkeep contrast(ink, dark.paper) >= 7`)
  assert.ok(read.ok)
  const judged = settle(read.value, ['paper', 'ink', 'soft', 'dark.paper', 'words'])
  assert.deepEqual(judged.ok && judged.value.read.unmeasurable.map(p => p.line), [9, 10, 11])
})

test('a colour is moved to the nearest lightness that reads on its ground, and keeps its hue', () => {
  const { values } = settled(`foundation a
colour
  dawn    = oklch(0.95 0.02 90)
  night   = oklch(0.2 0.02 260)
  grey    = oklch(0.6 0 0)
  orange  = oklch(0.71 0.19 42)
  by.day   = clear(orange, dawn, 4.5)
  by.night = clear(orange, night, 4.5)
  too.much = clear(orange, grey, 12)
  almost   = clear(oklch(0.5795 0.1 20), #ffffff, 4.5)
  words    = over(dawn, #ffffff, #101010)
  letters  = over(night, #ffffff, #101010)`)
  const colour = (name: string) => { const v = values.get(name)!.light; assert.ok(v.kind === 'colour'); return v.colour }
  const day = colour('by.day')
  assert.ok(contrast(day, colour('dawn')) >= 4.5 && contrast(day, colour('dawn')) < 4.7 && day.h === 42)
  assert.deepEqual(colour('by.night'), colour('orange'))
  // In 8 bits the red one would have 4.485.
  assert.ok(contrast(fromHex(toHex(colour('almost')))!, fromHex('#ffffff')!) >= 4.5)
  // On a middle grey nothing reaches 12; black comes nearest.
  assert.equal(colour('too.much').l, 0)
  assert.deepEqual([toHex(colour('words')), toHex(colour('letters'))], ['#101010', '#ffffff'])
})
