import { expect, it } from 'vitest'
import { checkedMastering, MasterBus, type Mastering } from './mastering'

const rate = 48_000
const flat: Mastering = { enabled: true, drive: 0, compression: 0, reverb: 0, bass: 0, mid: 0, treble: 0, gain: 0 }
const mix: Mastering = { enabled: true, drive: 57, compression: 65, reverb: 72, bass: 4, mid: -3, treble: 2, gain: 1.5 }
const silence = (frames: number) => new Float32Array(frames)
const tone = (hz: number, amplitude: number, hzRate = rate) =>
  Float32Array.from({ length: hzRate / 5 }, (_, i) => amplitude * Math.sin(2 * Math.PI * hz * i / hzRate))

function process(settings: Partial<Mastering>, left: Float32Array, right: Float32Array = silence(left.length), hzRate = rate) {
  const bus = new MasterBus(hzRate)
  bus.configure({ ...flat, ...settings })
  bus.process(left, right)
  return bus
}

function energy(samples: Float32Array) {
  return samples.reduce((sum, x) => sum + x * x, 0)
}

it('passes every sample bit through while unconfigured, disabled, cleared or flat, including a hot mix', () => {
  const bus = new MasterBus(rate, 0.25)
  const input = Float32Array.of(0, -0, 1.2, -0.9, 1e-17)
  for (const settings of [undefined, { ...mix, enabled: false }, flat, null]) {
    if (settings !== undefined) bus.configure(settings)
    const left = input.slice(), right = input.slice().reverse()
    bus.process(left, right)
    expect(new Uint32Array(left.buffer)).toEqual(new Uint32Array(input.buffer))
    expect(new Uint32Array(right.buffer)).toEqual(new Uint32Array(input.buffer).slice().reverse())
    expect(bus.ringing).toBe(false)
  }
})

it('takes a value snapshot and refuses invalid controls without changing the live sound', () => {
  const input = { ...mix, drive: 0.5, compression: 100, gain: -12, mid: 12 }
  const saved = checkedMastering(input)
  input.drive = 50
  expect(saved.drive).toBe(0.5)
  for (const bad of [null, [], {}, { ...mix, enabled: 1 }, { ...mix, drive: -1 }, { ...mix, gain: '0' },
    { ...mix, compression: NaN }, { ...mix, reverb: 100.1 }, { ...mix, bass: Infinity },
    { ...mix, mid: -12.1 }, { ...mix, treble: 12.1 }]) expect(() => checkedMastering(bad)).toThrow()
  const bus = new MasterBus(rate)
  bus.configure({ ...flat, gain: -6.5 })
  expect(() => bus.configure({ ...mix, gain: 13 })).toThrow()
  const sample = Float32Array.of(-0.5)
  bus.process(sample, silence(1))
  expect(sample[0]).toBeCloseTo(-0.5 * 10 ** (-6.5 / 20), 7)
})

it('drives both polarities symmetrically and adds an odd harmonic to a sine', () => {
  const left = tone(500, 0.2), right = left.map(x => -x)
  const harmonic = tone(1500, 1)
  const amplitude = () => 2 * left.reduce((sum, x, i) => sum + x * harmonic[i]!, 0) / left.length
  expect(amplitude()).toBeCloseTo(0, 6)
  process({ drive: 100 }, left, right)
  expect(Math.abs(amplitude())).toBeGreaterThan(0.001)
  expect(left.every((x, i) => x === -right[i]!)).toBe(true)
})

it('compresses sustained loud passages without moving the stereo image, then recovers on silence', () => {
  const left = silence(rate / 2).fill(0.5), right = left.map(x => -x / 4)
  const bus = process({ compression: 100 }, left, right)
  expect(left[0]).toBe(0.5)
  expect(left.at(-1)).toBeLessThan(0.25)
  expect(left.every((x, i) => x > 0 && right[i] === -x / 4)).toBe(true)
  expect(bus.ringing).toBe(false)
  bus.process(silence(rate), silence(rate))
  const soft = Float32Array.of(0.04)
  bus.process(soft, silence(1))
  expect(soft[0]).toBe(Math.fround(0.04))
})

it('limits the louder channel after output gain, scaling the quieter channel by the same amount', () => {
  for (const ceiling of [1, 0.25]) {
    const bus = new MasterBus(rate, ceiling)
    bus.configure({ ...flat, gain: 12 })
    const left = Float32Array.of(0.25, -1), right = Float32Array.of(-1, 0.25)
    bus.process(left, right)
    expect(Array.from(left)).toEqual([ceiling / 4, -ceiling])
    expect(Array.from(right)).toEqual([-ceiling, ceiling / 4])
  }
  const soft = new MasterBus(rate, 0.2)
  soft.configure({ ...flat, gain: 3 })
  const output = Float32Array.of(1)
  soft.process(output, silence(1))
  expect(output[0]).toBeLessThanOrEqual(0.2)
  expect(output[0]).toBeCloseTo(0.2, 6)
})

// Allow the filters to settle, then measure an integral number of cycles.
function response(settings: Partial<Mastering>, hz: number, hzRate: number) {
  const source = tone(hz, 0.04, hzRate), left = source.slice(), right = silence(source.length)
  process(settings, left, right, hzRate)
  expect(energy(right)).toBe(0)
  return 10 * Math.log10(energy(left.subarray(left.length / 2)) / energy(source.subarray(source.length / 2)))
}

it('uses the same shelf frequencies and mid gain across playback and file sample rates', () => {
  for (const hzRate of [44_100, rate, 96_000]) {
    expect(response({ bass: 12 }, 180, hzRate)).toBeCloseTo(6, 3)
    expect(response({ bass: 12 }, 40, hzRate)).toBeGreaterThan(11.8)
    expect(response({ bass: 12 }, 4500, hzRate)).toBeCloseTo(0, 2)
    expect(response({ mid: -7.5 }, 1000, hzRate)).toBeCloseTo(-7.5, 3)
    expect(response({ mid: -7.5 }, 40, hzRate)).toBeCloseTo(0, 1)
    expect(response({ treble: -12 }, 4500, hzRate)).toBeCloseTo(-6, 3)
    expect(response({ treble: -12 }, 40, hzRate)).toBeCloseTo(0, 3)
    expect(response({ treble: -12 }, 16_000, hzRate)).toBeLessThan(-11.8)
  }
})

it('lets filter memory decay to zeros and clears a bypassed band before reactivation', () => {
  const low = { ...flat, bass: 12, gain: -3 }
  const bus = process(low, Float32Array.of(0.1))
  expect(bus.ringing).toBe(true)
  const tail = silence(rate / 2)
  bus.process(tail, silence(tail.length))
  expect(energy(tail)).toBeGreaterThan(0)
  expect(energy(tail.subarray(rate / 4))).toBe(0)
  expect(bus.ringing).toBe(false)
  bus.process(Float32Array.of(0.1), silence(1))
  bus.configure({ ...low, bass: 0 })
  bus.configure(low)
  const end = silence(128)
  bus.process(end, silence(end.length))
  expect(energy(end)).toBe(0)
})

it('reports a pending stereo reflection during the quiet gap, then stops exactly at silence', () => {
  for (const hzRate of [8_000, 44_100, 96_000]) {
    const bus = process({ reverb: 100 }, Float32Array.of(0.4), silence(1), hzRate)
    const gap = silence(hzRate / 100)
    bus.process(gap, silence(gap.length))
    expect(energy(gap)).toBe(0)
    expect(bus.ringing).toBe(true)
    // A live fader move must not empty a delay line.
    bus.configure({ ...flat, reverb: 70, gain: -3 })
    const left = silence(hzRate), right = silence(hzRate)
    bus.process(left, right)
    expect(energy(left)).toBeGreaterThan(0)
    expect(energy(right)).toBeGreaterThan(0)
    expect(left.some((x, i) => x !== right[i])).toBe(true)
    expect(energy(left.subarray(hzRate / 2))).toBeLessThan(energy(left.subarray(0, hzRate / 2)))
    bus.process(silence(5 * hzRate), silence(5 * hzRate))
    expect(bus.ringing).toBe(false)
    const end = silence(4096), other = silence(4096)
    bus.process(end, other)
    expect(energy(end) + energy(other)).toBe(0)
  }
})

it('discards old reflections on effect bypass, whole bus bypass and disconnect', () => {
  const wet = { ...flat, reverb: 60, gain: 3 }
  for (const off of [{ ...wet, reverb: 0 }, { ...wet, enabled: false }, flat, null]) {
    const bus = process(wet, silence(1), Float32Array.of(0.25))
    expect(bus.ringing).toBe(true)
    bus.configure(off)
    expect(bus.ringing).toBe(false)
    bus.configure(wet)
    const left = silence(rate / 2), right = silence(rate / 2)
    bus.process(left, right)
    expect(energy(left) + energy(right)).toBe(0)
  }
})

it('keeps both passes identical across uneven blocks, duplicate configuration and a seek reset', () => {
  const left = tone(440, 0.3), right = tone(440, -0.1)
  left[0] = 2
  const first = left.slice(), second = right.slice()
  const bus = process(mix, first, second)
  expect(bus.ringing).toBe(true)
  bus.reset()
  expect(bus.ringing).toBe(false)
  for (const size of [128, 4096, 113]) {
    const a = left.slice(), b = right.slice()
    for (let i = 0; i < a.length; i += size) {
      if (i > 0) bus.configure({ ...mix })
      bus.process(a.subarray(i, i + size), b.subarray(i, i + size))
    }
    expect(a).toEqual(first)
    expect(b).toEqual(second)
    bus.reset()
  }
})

it('applies drive, compression, room, tone and output gain in sequence', () => {
  const expected = tone(440, 0.12), actual = expected.slice()
  const other = silence(expected.length), right = silence(expected.length)
  const { drive, compression, reverb, bass, mid, treble, gain } = mix
  for (const step of [{ drive }, { compression }, { reverb }, { bass, mid, treble }, { gain }])
    process(step, expected, other)
  process(mix, actual, right)
  // Separate buses round to float32 after every stage.
  expect(actual.every((x, i) => Math.abs(x - expected[i]!) < 1e-6)).toBe(true)
  expect(right.every((x, i) => Math.abs(x - other[i]!) < 1e-6)).toBe(true)
})

it('rejects malformed channel data and parameters without leaving a poisoned delay line', () => {
  for (const invalid of [0, Infinity, NaN, -1, 1.5]) expect(() => new MasterBus(invalid)).toThrow()
  for (const invalid of [0, Infinity, NaN, -1, 1.1]) expect(() => new MasterBus(rate, invalid)).toThrow()
  const bus = new MasterBus(rate)
  bus.configure(mix)
  const empty = silence(0)
  bus.process(empty, empty)
  expect(() => bus.process(silence(1), silence(2))).toThrow()
  const shared = silence(8)
  expect(() => bus.process(shared.subarray(0, 4), shared.subarray(1, 5))).toThrow()
  bus.process(shared.subarray(0, 4), shared.subarray(4))
  for (const sample of [Infinity, -Infinity, NaN]) {
    expect(() => bus.process(Float32Array.of(1, sample), silence(2))).toThrow()
    const left = silence(rate / 2), right = silence(left.length)
    bus.process(left, right)
    expect(energy(left) + energy(right)).toBe(0)
  }
})
