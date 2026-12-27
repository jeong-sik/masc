import { expect, it, vi } from 'vitest'
import { arithmeticOf } from './arithmetic'
import type { Backing } from './backing'
import { exportWave, type WaveOptions } from './export-wave'
import { arithmeticProgram } from './player'
import { meter, midiFile, note, smallFont, tempo } from './test-support/files'
import { audio, DIVISION, file, LocalWorker, MAXIMUM, RATE, Samples, signal, source, TAIL, useWaveWorker } from './test-support/wave'

vi.mock('./arithmetic', () => ({ arithmeticOf: vi.fn() }))
vi.mock('./player', () => ({ arithmeticProgram: vi.fn() }))

useWaveWorker()
const start = { tick: 0, seconds: 0 }
const pcm = (...levels: number[]) => levels.map(level => Math.round(level * 32767))
const stem = (level: number) => new Float32Array(DIVISION).fill(level)
const recording = (...channels: Float32Array[]): Omit<Backing, 'id'> =>
  ({ clip: { sampleRate: RATE, channels }, points: [start] })
const master = { enabled: true, drive: 0, compression: 0, reverb: 0, bass: 0, mid: 0, treble: 0, gain: 0 }
const quietInstrument = () => vi.mocked(arithmeticOf).mockImplementation(() => new Samples(1 / 16))

it('opts in per job, mixes stereo pan and volume before mastering and preserves editor buffers', async () => {
  quietInstrument()
  const midi = source(), original = midi.slice()
  const left = stem(0.5), right = stem(-0.125)
  const settings = { mode: 'tape' as const, cents: 0, pan: 0.5, inSeconds: 0, outSeconds: left.length / RATE }
  const backing = { source: { ...recording(left, right), settings }, volume: 0.5 }
  const mix = async (options: WaveOptions) =>
    audio(await exportWave(midi, async () => file(), signal(), { ...options, normalize: false }))
  const both = await mix({ backing })
  expect(both.sample(0)).toEqual(pcm(0.125, -0.0625))
  expect(both.sample(2205)).toEqual(pcm(0.375, -0.1875))
  const reduced = await mix({ backing, mastering: { ...master, gain: -6 } })
  const trim = 10 ** (-6 / 20)
  expect(reduced.sample(2205)).toEqual(pcm(0.375 * trim, -0.1875 * trim))
  const without = await mix({})
  expect(without.sample(0)).toEqual([0, 0])
  expect(without.sample(2205)).toEqual(pcm(0.25, -0.125))
  expect(midi).toEqual(original)
  expect([left.length, right.length]).toEqual([DIVISION, DIVISION])
  expect(left.every(value => value === 0.5) && right.every(value => value === -0.125)).toBe(true)
  expect(backing.source).not.toHaveProperty('id')
})

it('keeps the count and click during solo and uses a sync point beyond B to locate A', async () => {
  quietInstrument()
  const midi = midiFile(DIVISION, 7000, [
    ...note(0, 6500, 60), tempo(1000, 1_000_000), meter(1000, 1, 3), meter(3000, 1, 3),
  ])
  // The anchor at tick 6500 is 12000 playback frames from zero, so the
  // source advances by 1/4 sample per frame. A is frame 2000, sample 500.
  const sampleRate = RATE / 2
  const channel = new Float32Array(4096).fill(0.75, 0, 500)
  channel[500] = 0.25
  channel[501] = 0.5
  channel[1250] = 0.125
  const points = [start, { tick: 6500, seconds: 3000 / sampleRate }]
  const backing = { source: { clip: { sampleRate, channels: [channel] }, points, solo: true }, volume: 1 }
  const drums = vi.fn(async () => ({ id: 'click', bytes: smallFont([128, 0]) }))
  const result = await audio(await exportWave(midi, drums, signal(), {
    range: { startTick: 1500, endTick: 5500 }, countIn: true, metronome: true, normalize: false, backing,
  }))
  const count = DIVISION // one eighth at 60 BPM
  expect(drums).toHaveBeenCalledTimes(1)
  expect(result.frames).toBe(count + 8000)
  expect(result.sample(0)).toEqual(pcm(0.25, -0.125))
  expect(result.sample(count - 1)).toEqual([0, 0])
  expect(result.sample(count)).toEqual(pcm(0.25, 0.25))
  expect(result.sample(count + 1)).toEqual(pcm(0.3125, 0.3125))
  expect(result.sample(count + 4)).toEqual(pcm(0.5, 0.5))
  expect(result.sample(count + 3000)).toEqual(pcm(0.375, 0))
})

it('allows a recording without note instruments, applies trim and meters a middle excerpt in both passes', async () => {
  const midi = midiFile(DIVISION, DIVISION, [])
  const range = { startTick: 4100, endTick: 16_000 }
  const settings = { mode: 'tape' as const, cents: 0, pan: -1, inSeconds: 4300 / RATE, outSeconds: 8450 / RATE }
  const backing = { source: { ...recording(stem(0.125)), settings }, volume: 1 }
  const fonts = vi.fn(async () => file())
  const result = await audio(await exportWave(midi, fonts, signal(), { range, backing }))
  expect(fonts).not.toHaveBeenCalled()
  expect(result.frames).toBe(range.endTick - range.startTick)
  expect(result.sample(199)).toEqual([0, 0])
  expect(result.sample(200)).toEqual([Math.round(MAXIMUM), 0])
  expect(result.sample(4349)).toEqual([Math.round(MAXIMUM), 0])
  expect(result.sample(4350)).toEqual([0, 0])
})

it('cuts the recording at B but prints the instrument release', async () => {
  quietInstrument()
  const midi = midiFile(DIVISION, DIVISION, note(0, DIVISION, 60))
  const range = { startTick: 4097, endTick: 12_300 }
  const backing = { source: recording(stem(0.25).fill(0.5, range.endTick)), volume: 1 }
  const options = { range, normalize: false }
  const dry = await audio(await exportWave(midi, async () => file(), signal(), options))
  const mix = await audio(await exportWave(midi, async () => file(), signal(), { ...options, backing }))
  const length = range.endTick - range.startTick
  expect(mix.frames).toBe(length + TAIL)
  expect(mix.sample(0)).toEqual(pcm(0.5, 0.125))
  expect(mix.sample(length)[0]).toBeGreaterThan(0)
  expect(mix.sample(length)).toEqual(dry.sample(length))
})

it('preserves a release at its own level when the recording ended before A', async () => {
  quietInstrument()
  const midi = midiFile(DIVISION, DIVISION, note(0, 1000, 60))
  const range = { startTick: 1000, endTick: 3000 }
  const settings = { mode: 'tape' as const, cents: 0, pan: 0, inSeconds: 0, outSeconds: 500 / RATE }
  const backing = { source: { ...recording(stem(0.5)), settings }, volume: 1 }
  const result = await audio(await exportWave(midi, async () => file(), signal(), { backing, range }))
  expect(result.sample(0)).toEqual(pcm(0.125, -0.0625))
  expect(result.sample(TAIL)).toEqual([0, 0])
})

it('keeps elastic grains inside the excerpt and lets the master reverb decay beyond B', async () => {
  const range = { startTick: 5001, endTick: 14_101 }
  const settings = { mode: 'elastic' as const, cents: 700, pan: 0, inSeconds: 0, outSeconds: DIVISION / RATE }
  const render = async (outside: number) => {
    const samples = stem(outside)
    for (let i = range.startTick; i < range.endTick; i++) samples[i] = Math.sin(i / 11) * 0.25
    const backing = { source: { ...recording(samples), settings, solo: true }, volume: 0.5 }
    return exportWave(source(), async () => file(), signal(), {
      backing, range, normalize: false, mastering: { ...master, reverb: 70 },
    })
  }
  const quiet = await render(0), loud = await render(1)
  const result = await audio(loud)
  const length = range.endTick - range.startTick
  expect(result.frames).toBeGreaterThan(length)
  let peak = 0
  for (let i = length; i < result.frames; i++) peak = Math.max(peak, Math.abs(result.sample(i)[0]!))
  expect(peak).toBeGreaterThan(2)
  const reference = new Uint8Array(await quiet.arrayBuffer())
  const actual = new Uint8Array(await loud.arrayBuffer())
  expect(actual.length).toBe(reference.length)
  expect(actual.every((byte, i) => byte === reference[i])).toBe(true)
})

it('rejects stems, invalid faders, channels and stale anchors before requesting sound assets', async () => {
  const track = recording(stem(0.25))
  const missing = new Array<Float32Array>(2)
  missing[0] = stem(0.125)
  const cases: WaveOptions[] = [
    { stems: true, backing: { source: track, volume: 1 } },
    ...[0, -1, 1.01, NaN, Infinity].map(volume => ({ backing: { source: track, volume } })),
    ...[
      { ...track, points: [] },
      { ...track, points: [start, { tick: 0, seconds: 0.125 }] },
      { ...track, points: [start, { tick: DIVISION + 1, seconds: 0.125 }] },
      { ...track, points: [start, { tick: 200, seconds: 1 }] },
      { ...track, clip: { sampleRate: RATE, channels: missing } },
      recording(stem(0), new Float32Array(1)),
      recording(stem(0), stem(0), stem(0)),
      { ...track, settings: { mode: 'tape' as const, cents: 0, pan: 2, inSeconds: 0, outSeconds: 0.5 } },
    ].map(invalid => ({ backing: { source: invalid, volume: 1 } })),
  ]
  const fonts = vi.fn(async () => file())
  for (const options of cases) await expect(exportWave(source(), fonts, signal(), options)).rejects.toThrow()
  expect(fonts).not.toHaveBeenCalled()
  expect(arithmeticProgram).not.toHaveBeenCalled()
  expect(LocalWorker.jobs.every(worker => worker.terminated === 1)).toBe(true)
})

it('rejects silence and invalid samples without substituting the soloed-out instrument', async () => {
  const fonts = vi.fn(async () => file())
  for (const value of [0, NaN, Infinity]) {
    const backing = { source: { ...recording(stem(value)), solo: true }, volume: 1 }
    await expect(exportWave(source(), fonts, signal(), { backing })).rejects.toThrow()
  }
  expect(fonts).not.toHaveBeenCalled()
})

it('can cancel and retry a solo mix without detaching the source or sharing later editor changes', async () => {
  const track = stem(0.375)
  const backing = { source: { ...recording(track), solo: true }, volume: 0.5 }
  const fonts = vi.fn(async () => file())
  const controller = new AbortController()
  const aborted = exportWave(source(), fonts, controller.signal, {
    backing, onProgress: ratio => { if (ratio > 0) controller.abort() },
  })
  await expect(aborted).rejects.toMatchObject({ name: 'AbortError' })
  expect(track.length).toBe(DIVISION)
  expect(track.every(value => value === 0.375)).toBe(true)
  const retry = exportWave(source(), fonts, signal(), { backing, normalize: false })
  track.fill(-0.125)
  const result = await audio(await retry)
  expect(result.sample(2205)).toEqual(pcm(0.1875, 0.1875))
  expect(track[2205]).toBe(-0.125)
  expect(fonts).not.toHaveBeenCalled()
  expect(LocalWorker.jobs.map(job => job.terminated)).toEqual([1, 1])
})
