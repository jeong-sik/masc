// foundation.css in a page of its own, held against the values of the engine.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { valueOf } from '../src/carry/decided.ts'
import { foundationCss } from '../src/carry/styles.ts'
import { cssName } from '../src/css.ts'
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
  gap = 40px..20px
  gap.more = gap * (1..2) + text.size
  gap.rest = 100px - (gap - 4px) * 2
  column = screen * 0.5
  share = 12%`

test('foundation.css comes to the values of the engine on every screen, light and dark', { ...drawing, timeout: 300_000 }, async t => {
  const made = decided(SHAPES), screen = screenOf(made.values), eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const all = (kind: Value['kind']) => made.read.definitions.map(d => d.name).filter(name => valueOf(made, name, false).kind === kind)
  const lengths = all('number'), colours = all('colour'), page = await eyes.open()
  await page.run((css: string) => { document.head.append(Object.assign(document.createElement('style'), { textContent: css })) }, foundationCss(made, []).css)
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
    const at = ({ unit, narrow, wide }: Span) => (unit === 'px' ? narrow + (wide - narrow) * along : wide)
    for (const [i, come] of (await read('margin-left', lengths)).entries()) {
      const value = valueOf(made, lengths[i]!, dark)
      assert.ok(value.kind === 'number' && Math.abs(parseFloat(come) - at(value)) < 0.01, `${lengths[i]} ${where} is ${come}, not ${JSON.stringify(value)}`)
    }
    for (const [i, come] of (await read('color', colours)).entries()) {
      const value = valueOf(made, colours[i]!, dark), [l = 0, x = 0, y = 0, a = 1] = [...come.matchAll(/-?[\d.]+(?:e-?\d+)?/g)].map(([number]) => Number(number))
      assert.ok(value.kind === 'colour')
      // A browser tells a colour by chroma and hue, or by two axes.
      const { colour } = value, turned = (chroma: number, hue: number) => [chroma * Math.cos((hue * Math.PI) / 180), chroma * Math.sin((hue * Math.PI) / 180)]
      const wanted = [colour.l, ...turned(colour.c, colour.h), colour.a], got = [l, ...(come.startsWith('oklab') ? [x, y] : turned(x, y)), a]
      assert.ok(got.every((n, k) => Math.abs(n - wanted[k]!) < 1e-3), `${colours[i]} ${where} is ${come}, not ${JSON.stringify(colour)}`)
    }
  }
})
