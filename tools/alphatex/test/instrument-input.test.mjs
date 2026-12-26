import assert from 'node:assert/strict'
import test from 'node:test'
import { fundamental, stringCents } from '../studio-web/instrument-input-tuner.mjs'

test('a low bass or guitar fundamental survives a louder overtone, DC offset and different input rates', () => {
  for (const rate of [44100, 48000, 96000]) {
    for (const hz of [30.87, 82.41, 329.63, 442]) {
      const samples = Float32Array.from({ length: 32768 }, (_, i) => {
        const angle = 2 * Math.PI * hz * i / rate
        return 0.03 + 0.25 * Math.sin(angle) + 0.35 * Math.sin(2 * angle)
      })
      const heard = fundamental(samples, rate)
      assert.ok(heard !== null && Math.abs(1200 * Math.log2(heard / hz)) < 3, JSON.stringify({ rate, hz, heard }))
    }
  }
})

test('silence and a stationary input do not indicate a pitch', () => {
  const samples = new Float32Array(32768)
  assert.equal(fundamental(samples, 48000), null)
  assert.equal(fundamental(samples.fill(0.03), 48000), null)
  assert.equal(fundamental(samples.fill(0.03).subarray(0, 128), 48000), null)
})

test('individual strings use the selected A pitch and sub-bin peaks, leaving quiet strings blank', () => {
  const reference = 442
  const bins = new Float32Array(16384).fill(-120)
  const step = 48000 / (2 * bins.length)
  const strum = [[40, -14], [45, 22], [50, 3], [55, 0], [64, -9]]
  for (const [pitch, cents] of strum) {
    const center = reference * 2 ** ((pitch - 69 + cents / 100) / 12) / step
    const peak = Math.round(center)
    for (let i = peak - 1; i <= peak + 1; i++) bins[i] = -20 - 4 * (i - center) ** 2
  }
  for (const [pitch, cents] of strum) {
    assert.equal(stringCents(bins, step, pitch, reference), cents)
  }
  assert.equal(stringCents(bins, step, 59, reference), null)
  assert.equal(stringCents(bins, step, 55, 440), 8)
})
