// Mobile touch and coarse-pointer emulation for phone frames, with explicit
// desktop resets so state never leaks between frames in one page session.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw, emulate, emulationOf } from '../src/eyes/look.ts'
import { readFrame } from '../src/frames.ts'
import { atMoments } from '../src/moments.ts'
import type { Stage } from '../src/states.ts'
import { browser, drawing } from './program.ts'

test('phone frames enable mobile touch and coarse-pointer media features, and non-phone frames reset them', async () => {
  const phone = readFrame('390 dark')!, desk = readFrame('1440')!, fixed = readFrame('390x844')!
  assert.deepEqual(emulationOf(phone), {
    metrics: { width: 390, height: 844, deviceScaleFactor: 1, mobile: true },
    touch: { enabled: true, maxTouchPoints: 5 },
    media: {
      features: [
        { name: 'prefers-color-scheme', value: 'dark' },
        { name: 'pointer', value: 'coarse' },
        { name: 'hover', value: 'none' },
        { name: 'any-pointer', value: 'coarse' },
        { name: 'any-hover', value: 'none' },
      ],
    },
  })
  assert.deepEqual(emulationOf(desk), {
    metrics: { width: 1440, height: 900, deviceScaleFactor: 1, mobile: false },
    touch: { enabled: false },
    media: {
      features: [
        { name: 'prefers-color-scheme', value: 'light' },
        { name: 'pointer', value: 'fine' },
        { name: 'hover', value: 'hover' },
        { name: 'any-pointer', value: 'fine' },
        { name: 'any-hover', value: 'hover' },
      ],
    },
  })
  assert.equal(emulationOf(fixed).metrics.mobile, false)
  assert.deepEqual(emulationOf(fixed).touch, { enabled: false })

  const calls: { readonly method: string; readonly params: Record<string, unknown> | undefined }[] = []
  const fake = {
    async call(method: string, params?: Record<string, unknown>): Promise<Record<string, unknown>> {
      calls.push({ method, params })
      return {}
    },
  }
  await emulate(fake, phone)
  await emulate(fake, desk)
  assert.deepEqual(calls.map(c => c.method), [
    'Emulation.setDeviceMetricsOverride', 'Emulation.setTouchEmulationEnabled', 'Emulation.setEmulatedMedia',
    'Emulation.setDeviceMetricsOverride', 'Emulation.setTouchEmulationEnabled', 'Emulation.setEmulatedMedia',
  ])
  assert.equal(calls[0]!.params?.['mobile'], true)
  assert.deepEqual(calls[1]!.params, { enabled: true, maxTouchPoints: 5 })
  assert.equal(calls[3]!.params?.['mobile'], false)
  assert.deepEqual(calls[4]!.params, { enabled: false })
})

test('atMoments preserves phone pointer and hover media features alongside prefers-reduced-motion', async () => {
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
      { name: 'pointer', value: 'coarse' },
      { name: 'hover', value: 'none' },
      { name: 'any-pointer', value: 'coarse' },
      { name: 'any-hover', value: 'none' },
      { name: 'prefers-reduced-motion', value: 'no-preference' },
    ],
  })
})

test('pointer, hover, and touch state switches cleanly between phone and desktop frames on one page', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const html = compose({ html: '<p>Touch and mouse</p>', lang: 'en', css: '', parts: [], assets: new Map() }).drawn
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
    }))
    await page.see(readFrame('390')!)
    assert.deepEqual(await read(), { coarse: true, fine: false, noHover: true, hover: false, anyCoarse: true, anyFine: false, anyNoHover: true, anyHover: false, touchPoints: 5 })
    await page.see(readFrame('1440')!)
    assert.deepEqual(await read(), { coarse: false, fine: true, noHover: false, hover: true, anyCoarse: false, anyFine: true, anyNoHover: false, anyHover: true, touchPoints: 0 })
    await page.see(readFrame('390')!)
    assert.equal((await read()).coarse, true)
    await page.see(readFrame('390x844')!)
    assert.deepEqual(await read(), { coarse: false, fine: true, noHover: false, hover: true, anyCoarse: false, anyFine: true, anyNoHover: false, anyHover: true, touchPoints: 0 })
  } finally {
    await page.close()
  }
})
