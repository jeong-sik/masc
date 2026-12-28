import { expect, it, vi } from 'vitest'
import { arithmeticOf } from './arithmetic'
import { exportWave } from './export-wave'
import { midiFile, note, said, type Said } from './test-support/files'
import { audio, DIVISION, file, MAXIMUM, Samples, signal, TAIL, useWaveWorker } from './test-support/wave'

// Use the actual MIDI rules to generate orders. Only the sample arithmetic
// is replaced. Samples lets us distinguish a sustained note from its tail.
vi.mock('./arithmetic', () => ({ arithmeticOf: vi.fn() }))
vi.mock('./player', () => ({ arithmeticProgram: vi.fn() }))
useWaveWorker()

const A = 1000, B = 3000
const down = said(0, 0xb0, 64, 64)
const up = (tick: number) => said(tick, 0xb0, 64, 63)
const released = note(0, A - 1, 60)
const port = (index: number) => said(0, 0xff, 0x21, 1, index)

async function excerpt(events: readonly Said[], rms = false) {
  vi.mocked(arithmeticOf).mockImplementation(() => new Samples(1 / 32))
  const midi = midiFile(DIVISION, B + 100, events)
  return audio(await exportWave(midi, async () => file(), signal(), {
    range: { startTick: A, endTick: B }, stems: true,
    normalize: !rms, rmsDb: rms ? -18 : undefined,
  }))
}

it.each([true, false])('normalizes a sustained chord, leaving a release at A at playback gain (RMS %s)', async rms => {
  const chord = [down, ...released, said(0, 0x90, 67, 100), said(A - 10, 0x90, 67, 0)]
  const held = await excerpt([...chord, up(B)], rms)
  expect(held.frames).toBe(B - A)
  if (rms) expect(held.rmsDb()).toBeCloseTo(-18, 2)
  else expect(held.sample(0)[0]).toBe(Math.round(MAXIMUM))
  for (const lift of [A - 1, A]) {
    const tail = await excerpt([...chord, up(lift), ...note(B, 80, 64)], rms)
    expect(tail.sample(0)).toEqual([2048, -1024])
    expect(tail.sample(TAIL)).toEqual([0, 0])
  }
})

it('uses the messages in order at the first frame and detects even one sustained frame', async () => {
  const on = said(0, 0x90, 60, 100), off = said(A, 0x80, 60, 0)
  const hold = said(A, 0xb0, 64, 127)
  expect((await excerpt([on, off, hold])).sample(0)[0]).toBe(2048)
  expect((await excerpt([on, hold, off, up(A + 1)])).sample(0)[0]).toBe(Math.round(MAXIMUM))
  expect((await excerpt([down, ...released, up(A), ...note(A + 20, 200, 64)])).sample(20)[0]).toBe(Math.round(MAXIMUM))
})

it('uses the pedal of the sounding channel and port and releases only the retriggered key', async () => {
  const other = await excerpt([down, ...note(0, A - 1, 60, 100, 1)])
  expect(other.sample(0)[0]).toBe(2048)
  const elsewhere = await excerpt([port(2), down, port(3), ...released])
  expect(elsewhere.sample(0)[0]).toBe(2048)
  const retrigger = await excerpt([...released, said(100, 0x90, 60, 64)])
  expect(retrigger.sample(0)[0]).toBe(2048)
  const separate = await excerpt([...released, ...note(100, B, 67)])
  expect(separate.sample(0)[0]).toBe(Math.round(MAXIMUM))
})

it('follows lifts, controller reset and silence while the pedal is down', async () => {
  const chord = [down, ...note(0, B, 60), said(A - 1, 0xb0, 123, 0)]
  expect((await excerpt(chord)).sample(0)[0]).toBe(Math.round(MAXIMUM))
  for (const controller of [120, 121]) {
    const result = await excerpt([...chord, said(A, 0xb0, controller, 0)])
    expect(result.sample(0)[0]).toBe(2048)
  }
  const stillHeld = await excerpt([down, ...note(0, B, 60), said(A, 0xb0, 121, 0)])
  expect(stillHeld.sample(0)[0]).toBe(Math.round(MAXIMUM))
})
