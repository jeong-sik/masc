// The names of a foundation in a page of their own, held against the values of
// the engine: as a drawing has them, and as foundation.css says them.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { componentsOf } from '../src/carry/components/part.ts'
import { type Decided, valueOf } from '../src/carry/decided.ts'
import { foundationCss, groundCss } from '../src/carry/styles.ts'
import { fitted } from '../src/colour.ts'
import { cssName, toCss } from '../src/css.ts'
import type { Span, Value } from '../src/expression.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { screenOf } from '../src/values.ts'
import { decided } from './decided.ts'
import { browser, drawing } from './program.ts'

/** Every way in which a value can be made of others. */
const SHAPES = `foundation shapes
screen = 390px..1440px
colour
  paper = oklch(0.96 0.004 174) | dark: oklch(0.2 0.01 50)
  ink = oklch(0.22 0.02 60) | dark: oklch(0.93 0.01 80)
  ink.soft = mix(ink, paper, share)
  glaze = clear(oklch(0.46 0.13 262), paper, 4.5)
  veil = alpha(ink, 12%)
  veil.mixed = mix(veil, paper, 50%)
  bright = #ff5500 | dark: mix(#ff5500, ink, 20%)
  // sRGB has no room for the first of these, nor for what comes of the last two.
  loud = oklch(0.7 0.4 150)
  loud.soft = mix(loud, paper, 40%)
  loud.veil = alpha(loud, 30%)
  sea = #0000ff
  leaf = #00ff00
  shore = mix(sea, leaf, 50%)
scale
  text.size = 16px..18px
  title.size = text.size * (2.4..3.6)
  down.size = (3..2) * text.size
  odd.size = (text.size + 2px) * (2..3)
  half.size = title.size / 2 - 4px
  night.size = 10px..20px | dark: 12px..30px
  night.more = night.size * (1..2)
  night.only = 10px | dark: text.size * (2..3)
space
  wall = 32px..56px
  gap = 40px..20px
  gap.more = gap * (1..2) + text.size
  gap.rest = 100px - (gap - 4px) * 2
  column = screen * 0.5
  share = 12%`

// Both ends of a length are held closer than what lies between them: a box is a 64th of a pixel smaller where one falls a hair short.
const NEAR = 0.01, EXACT = 1e-4

const SHEETS: Readonly<Record<string, (made: Decided) => string>> = { 'a drawing': ({ read, values }) => toCss(read, values), 'foundation.css': made => foundationCss(made, []).css }
for (const [sheet, write] of Object.entries(SHEETS)) test(`every name in ${sheet} comes to its value on every screen, light and dark`, { ...drawing, timeout: 300_000 }, async t => {
  const made = decided(SHAPES), screen = screenOf(made.values), eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const all = (kind: Value['kind']) => made.read.definitions.map(d => d.name).filter(name => valueOf(made, name, false).kind === kind)
  const lengths = all('number'), colours = all('colour'), page = await eyes.open()
  await page.run((css: string) => { document.head.append(Object.assign(document.createElement('style'), { textContent: css })) }, write(made))
  /** What a property comes to when it is given each of these names. */
  const read = (property: string, names: readonly string[]) => page.run((property: string, names: string[]) => names.map(name => {
    const e = document.createElement('i')
    e.style.setProperty(property, `var(${name})`)
    document.body.append(e)
    const come = getComputedStyle(e).getPropertyValue(property)
    e.remove()
    return come
  }), property, names.map(cssName))
  for (const width of [320, 390, 700, 1440, 1920]) for (const dark of [false, true]) {
    await page.call('Emulation.setDeviceMetricsOverride', { width, height: 900, deviceScaleFactor: 1, mobile: false })
    await page.call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
    const where = `at ${width}${dark ? ' dark' : ''}`, along = Math.min(1, Math.max(0, (width - screen.narrow) / (screen.wide - screen.narrow)))
    const at = ({ unit, narrow, wide }: Span) => (unit === 'px' ? narrow + (wide - narrow) * along : wide), off = along === 0 || along === 1 ? EXACT : NEAR
    for (const [i, come] of (await read('margin-left', lengths)).entries()) {
      const value = valueOf(made, lengths[i]!, dark)
      assert.ok(value.kind === 'number' && Math.abs(parseFloat(come) - at(value)) < off, `${lengths[i]} ${where} is ${come}, not ${JSON.stringify(value)}`)
    }
    for (const [i, come] of (await read('color', colours)).entries()) {
      const value = valueOf(made, colours[i]!, dark), [l = 0, x = 0, y = 0, a = 1] = [...come.matchAll(/-?[\d.]+(?:e-?\d+)?/g)].map(([number]) => Number(number))
      assert.ok(value.kind === 'colour')
      // A browser tells a colour by chroma and hue, or by two axes.
      const colour = fitted(value.colour), turned = (chroma: number, hue: number) => [chroma * Math.cos((hue * Math.PI) / 180), chroma * Math.sin((hue * Math.PI) / 180)]
      const wanted = [colour.l, ...turned(colour.c, colour.h), colour.a], got = [l, ...(come.startsWith('oklab') ? [x, y] : turned(x, y)), a]
      assert.ok(got.every((n, k) => Math.abs(n - wanted[k]!) < 1e-3), `${colours[i]} ${where} is ${come}, not ${JSON.stringify(colour)}`)
    }
  }
})

const PART = '<article><h2>목요일</h2><p>Baked <a href="#a">slowly</a>, <small>48 left</small></p><ul><li>rye</li></ul><input value="a name"><button>Take one</button></article>'
// What stands beside the element is as high in every case.
const around = (wears: string) => `<h2>A site</h2><p>Its <a href="#a">words</a></p><input value="a field"><div ${wears} style="height: 900px">${PART}</div>`

test('an element that wears a foundation alone has all that a page has of it, and nothing around it changes', { ...drawing, timeout: 300_000 }, async t => {
  const made = decided('foundation slow-bread\ncolour\n  paper = #fff | dark: #111\n  ink = #222 | dark: #eee\ntype\n  text.face = "Georgia", serif\n  text.lead = 1.6\nscale\n  text.size = 18px')
  const eyes = await startBrowser(browser!), page = await eyes.open(), sheets = `${groundCss(made)}${foundationCss(made, []).css}`
  t.after(() => eyes.close())
  await page.call('Emulation.setDeviceMetricsOverride', { width: 700, height: 2000, deviceScaleFactor: 1, mobile: false })
  /** Every property of every element that is asked for. */
  const looks = (css: string, body: string, of: string) => page.run((css: string, body: string, of: string) => {
    document.documentElement.lang = 'ko'
    document.head.innerHTML = `<style>${css} body { margin: 0 }</style>`
    document.body.innerHTML = body
    return [...document.querySelectorAll(of)].map(e => { const look = getComputedStyle(e); return [e.tagName, ...[...look].map(name => `${name}: ${look.getPropertyValue(name)}`)] })
  }, css, body, of)
  for (const dark of [false, true]) {
    await page.call('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: dark ? 'dark' : 'light' }] })
    const alone = around('data-wear="slow-bread"'), site = 'html, body, body > :not(div), body > p *'
    assert.deepEqual(await looks(sheets, alone, 'article, article *'), await looks(sheets, PART, 'article, article *'))
    assert.deepEqual(await looks(sheets, alone, site), await looks('', around(''), site))
  }
})

test('a style of a part that ends too early, or has a bracket too many, takes nothing from the next one', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), page = await eyes.open()
  t.after(() => eyes.close())
  for (const first of ['.a { color: red', '.a { color: red } }', '@media (min-width: 1px) { .a { color: red }', '.a:is(p { color: red }', '.a { color: red } /* and', '.a::before { content: "a', '.a { background: url(a.png']) {
    const { css } = componentsOf([{ name: 'a-b', html: `<style>${first}</style><style>.b { color: blue }</style><p class="a"><b class="b"></b></p>` }], '').components.get('a-b')!
    const rules = await page.run((css: string) => { const sheet = new CSSStyleSheet(); sheet.replaceSync(css); return [...sheet.cssRules].map(rule => rule.cssText) }, css)
    assert.equal(rules.at(-1), '.b { color: blue; }', css)
  }
})
