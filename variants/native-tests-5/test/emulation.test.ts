// Mobile touch and coarse-pointer emulation for phone frames, and the mouse
// back for the frame that comes after one in the same drawing.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { draw, emulate, emulationOf } from '../src/eyes/look.ts'
import { readFrame } from '../src/frames.ts'
import { atMoments } from '../src/moments.ts'
import type { Stage } from '../src/states.ts'
import { browser, drawing } from './program.ts'

test('phone frames enable mobile touch and coarse-pointer emulation without shrinking viewport, and only the frame after one resets them', async () => {
  const phone = readFrame('390 dark')!, desk = readFrame('1440')!, fixed = readFrame('390x844')!
  assert.deepEqual(emulationOf(phone), {
    metrics: { width: 390, height: 844, deviceScaleFactor: 1, mobile: false },
    touch: { enabled: true, maxTouchPoints: 5 },
    mouseTouch: { enabled: true, configuration: 'mobile' },
    media: { features: [{ name: 'prefers-color-scheme', value: 'dark' }] },
  })
  assert.deepEqual(emulationOf(desk), {
    metrics: { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false },
    touch: { enabled: false },
    mouseTouch: { enabled: false, configuration: 'desktop' },
    media: { features: [{ name: 'prefers-color-scheme', value: 'light' }] },
  })
  assert.equal(emulationOf(fixed).metrics.mobile, false)
  assert.deepEqual(emulationOf(fixed).touch, { enabled: false })
  assert.deepEqual(emulationOf(fixed).mouseTouch, { enabled: false, configuration: 'desktop' })

  const calls: { readonly method: string; readonly params: Record<string, unknown> | undefined }[] = []
  const fake = {
    async call(method: string, params?: Record<string, unknown>): Promise<Record<string, unknown>> {
      calls.push({ method, params })
      return {}
    },
  }
  await emulate(fake, phone)
  await emulate(fake, desk, true)
  await emulate(fake, desk)
  assert.deepEqual(calls.map(c => c.method), [
    'Emulation.setDeviceMetricsOverride', 'Emulation.setTouchEmulationEnabled', 'Emulation.setEmitTouchEventsForMouse', 'Emulation.setEmulatedMedia',
    'Emulation.setDeviceMetricsOverride', 'Emulation.setTouchEmulationEnabled', 'Emulation.setEmitTouchEventsForMouse', 'Emulation.setEmulatedMedia',
    'Emulation.setDeviceMetricsOverride', 'Emulation.setEmulatedMedia',
  ])
  assert.equal(calls[0]!.params?.['mobile'], false)
  assert.deepEqual(calls[1]!.params, { enabled: true, maxTouchPoints: 5 })
  assert.deepEqual(calls[2]!.params, { enabled: true, configuration: 'mobile' })
  assert.equal(calls[4]!.params?.['mobile'], false)
  assert.deepEqual(calls[5]!.params, { enabled: false })
  assert.deepEqual(calls[6]!.params, { enabled: false, configuration: 'desktop' })
})

test('a phone is drawn with the finger that it is measured with, and every other frame with the mouse', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const RED = '#ff0000', BLUE = '#0000ff', PAPER = '#ffffff'
  // For a finger the button is higher, and red. The last strip of the page lies far below its window.
  const html = compose({
    html: `<style>body { margin: 0 } button { display: block; width: 200px; height: 32px; border: 0 } main { height: 6000px } footer { height: 40px }
      button, footer { background: ${BLUE} } @media (pointer: coarse) and (hover: none) { button { height: 48px } button, footer { background: ${RED} } }</style>
      <button aria-label="Order"></button><main></main><footer></footer>`,
    lang: 'en', css: '', parts: [], assets: new Map(),
  }).drawn
  const page = await draw(eyes, html)
  try {
    for (const [name, high, colour, below, last] of [
      ['390', 48, RED, RED, RED], ['1440', 32, BLUE, PAPER, BLUE], ['390 dark', 48, RED, RED, RED], ['390x844', 32, BLUE, PAPER, PAPER], ['390', 48, RED, RED, RED],
    ] as const) {
      const seen = await page.see(readFrame(name)!), { data, width, height, channels } = await page.pixels()
      const at = (x: number, y: number) => `#${Buffer.from(data.subarray((y * width + x) * channels, (y * width + x) * channels + 3)).toString('hex')}`
      assert.equal(seen.nodes.find(n => n.tag === 'button')?.h, high, `${name} was measured with the other pointer`)
      assert.deepEqual([at(10, 16), at(10, 40), at(10, height - 20)], [colour, below, last], `${name} was drawn with the other pointer`)
      // The colours that are counted are those of the first of its pictures.
      assert.ok(seen.palette.some(p => p.hex === colour) && !seen.palette.some(p => p.hex === (colour === RED ? BLUE : RED)), `${name}: ${seen.palette.map(p => p.hex).join(' ')}`)
    }
  } finally { await page.close() }
})

test('no picture is taken to change between a finger and a mouse, and the fonts stay', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), pictures: unknown[] = []
  t.after(() => eyes.close())
  const watched: Browser = { ...eyes, async open() {
    const page = await eyes.open()
    return { ...page, call(method, params) { if (method === 'Page.captureScreenshot') pictures.push(params); return page.call(method, params) } }
  } }
  const page = await draw(watched, '<!doctype html><style data-from="fonts"></style><style>p { background: url("rye.png") }</style><p>Rye</p>'), RULE = '@font-face { font-family: Oat; src: local("Oat") }'
  try {
    await page.carry(RULE)
    for (const [name, isFine] of [['1440', true], ['390', false], ['1440 dark', true], ['390 dark', false], ['390x844', true]] as const) {
      await page.wants(readFrame(name)!)
      const stands = await page.run(() => ({
        fine: matchMedia('(pointer: fine) and (hover: hover)').matches, coarse: matchMedia('(pointer: coarse) and (hover: none)').matches,
        dark: matchMedia('(prefers-color-scheme: dark)').matches, width: innerWidth, faces: document.querySelector('style[data-from="fonts"]')!.textContent,
      }))
      assert.deepEqual(stands, { fine: isFine, coarse: !isFine, dark: name.endsWith('dark'), width: Number.parseInt(name, 10), faces: RULE }, name)
    }
    assert.deepEqual(pictures, [])
    assert.deepEqual(page.refused, ['rye.png'], 'what a page asks for is told once, however often it is opened')
  } finally { await page.close() }
})

test('atMoments preserves frame prefers-color-scheme alongside prefers-reduced-motion', async () => {
  const mediaCalls: Record<string, unknown>[] = []
  const phone = readFrame('390 dark')!
  const stage = {
    seen: { frame: phone, whole: { x: 0, y: 0, width: 390, height: 844 }, facts: { height: 844 } },
    drawing: {
      async call(method: string, params?: Record<string, unknown>): Promise<Record<string, unknown>> {
        if (method === 'Emulation.setEmulatedMedia' && params) mediaCalls.push(params)
        return {}
      },
      async run() {
        return { moves: [] }
      },
    },
    values: new Map(),
  } as unknown as Stage
  const result = await atMoments(stage, { moments: [0], at: undefined, scale: 1 })
  assert.deepEqual(result, { missing: false })
  assert.equal(mediaCalls.length, 1)
  assert.deepEqual(mediaCalls[0], {
    features: [
      { name: 'prefers-color-scheme', value: 'dark' },
      { name: 'prefers-reduced-motion', value: 'no-preference' },
    ],
  })
})

test('pointer, hover, and touch state switches cleanly between phone and desktop frames in one drawing', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const html = compose({
    html: '<style>@media (pointer: coarse) { p { color: rgb(1, 2, 3) } } @media (pointer: fine) { p { color: rgb(4, 5, 6) } }</style><p>Touch and mouse</p>',
    lang: 'en', css: '', parts: [], assets: new Map(),
  }).drawn
  const page = await draw(eyes, html)
  try {
    const read = () => page.run(() => ({
      coarse: matchMedia('(pointer: coarse)').matches,
      fine: matchMedia('(pointer: fine)').matches,
      noHover: matchMedia('(hover: none)').matches,
      hover: matchMedia('(hover: hover)').matches,
      anyCoarse: matchMedia('(any-pointer: coarse)').matches,
      anyFine: matchMedia('(any-pointer: fine)').matches,
      anyNoHover: matchMedia('(any-hover: none)').matches,
      anyHover: matchMedia('(any-hover: hover)').matches,
      touchPoints: navigator.maxTouchPoints,
      colour: getComputedStyle(document.querySelector('p')!).color,
    }))
    await page.see(readFrame('390')!)
    assert.deepEqual(await read(), { coarse: true, fine: false, noHover: true, hover: false, anyCoarse: true, anyFine: false, anyNoHover: true, anyHover: false, touchPoints: 5, colour: 'rgb(1, 2, 3)' })
    await page.see(readFrame('1440')!)
    assert.deepEqual(await read(), { coarse: false, fine: true, noHover: false, hover: true, anyCoarse: false, anyFine: true, anyNoHover: false, anyHover: true, touchPoints: 0, colour: 'rgb(4, 5, 6)' })
    await page.see(readFrame('390')!)
    assert.equal((await read()).coarse, true)
    await page.see(readFrame('390x844')!)
    assert.deepEqual(await read(), { coarse: false, fine: true, noHover: false, hover: true, anyCoarse: false, anyFine: true, anyNoHover: false, anyHover: true, touchPoints: 0, colour: 'rgb(4, 5, 6)' })
  } finally {
    await page.close()
  }
})
