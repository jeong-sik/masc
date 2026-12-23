// @vitest-environment node
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import * as alphaTab from '@coderline/alphatab'
import { describe, expect, it } from 'vitest'
import { parseSmfBytes } from './alphatab-score'

const soundFont = new Uint8Array(
  readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/soundfont/sonivox.sf2')),
)

/** Format 0 SMF: one quarter note, preceded by `setup` events at tick 0. */
function smf(channel: number, key: number, setup: readonly number[] = []): Uint8Array {
  const track = [
    ...setup,
    0x00, 0x90 | channel, key, 0x50,
    0x81, 0x40, 0x80 | channel, key, 0x00,
    0x00, 0xff, 0x2f, 0x00,
  ]
  return new Uint8Array([
    0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 0, 192,
    0x4d, 0x54, 0x72, 0x6b, 0, 0, 0, track.length,
    ...track,
  ])
}

/**
 * Renders the start of the file through the real synth with a sample sink for
 * output. `loadedBefore` is a file the same synth was given first.
 */
function render(bytes: Uint8Array, loadedBefore?: Uint8Array): number[] {
  const emitter = () => {
    const listeners = new Set<(value?: unknown) => void>()
    return {
      on: (fn: (value?: unknown) => void) => {
        listeners.add(fn)
        return () => listeners.delete(fn)
      },
      off: (fn: (value?: unknown) => void) => listeners.delete(fn),
      trigger: (value?: unknown) => listeners.forEach((fn) => fn(value)),
    }
  }
  const samples: number[] = []
  const output = {
    ready: emitter(),
    samplesPlayed: emitter(),
    sampleRequest: emitter(),
    sampleRate: 44100,
    open() { this.ready.trigger() },
    activate() {},
    play() {},
    pause() {},
    destroy() {},
    resetSamples() {},
    addSamples(chunk: Float32Array) { samples.push(...chunk) },
  }
  const synth = new alphaTab.synth.AlphaSynth(output as unknown as alphaTab.synth.ISynthOutput, 320)
  synth.loadSoundFont(soundFont, false)
  if (loadedBefore) synth.loadMidiFile(parseSmfBytes(alphaTab, loadedBefore).midiFile)
  synth.loadMidiFile(parseSmfBytes(alphaTab, bytes).midiFile)
  expect(synth.play()).toBe(true)
  for (let i = 0; i < 8; i += 1) output.sampleRequest.trigger()
  synth.destroy()
  return samples
}

/** Unlike toEqual, which takes minutes to list the differences of two waves. */
function sameSound(a: readonly number[], b: readonly number[]): boolean {
  return a.length === b.length && a.every((sample, index) => sample === b[index])
}

function expectAudible(samples: readonly number[]): void {
  expect(samples.length).toBeGreaterThan(0)
  expect(samples.every(Number.isFinite)).toBe(true)
  expect(samples.some((sample) => Math.abs(sample) > 0.01)).toBe(true)
}

describe('parseSmfBytes playback', () => {
  it('keeps a cross-track release, neutral bend, fractional tempo and final rest on the MIDI clock', () => {
    const track = (events: number[]) => [77, 84, 114, 107, 0, 0, 0, events.length, ...events]
    const bytes = Uint8Array.from([
      77, 84, 104, 100, 0, 0, 0, 6, 0, 1, 0, 2, 0, 96,
      ...track([0, 0xff, 0x51, 3, 7, 0xa1, 0x21, 0, 0xe0, 0, 64, 0, 0x90, 69, 88, 0, 0xff, 47, 0]),
      ...track([120, 0x80, 69, 31, 32, 0xff, 47, 0]),
    ])
    const { events } = parseSmfBytes(alphaTab, bytes).midiFile
    const offs = events.filter((e): e is alphaTab.midi.NoteOffEvent => e instanceof alphaTab.midi.NoteOffEvent)
    expect(offs.map(e => [e.tick, e.noteVelocity])).toEqual([[120, 31]])
    expect(events.find(e => e instanceof alphaTab.midi.PitchBendEvent)?.value).toBe(8192)
    expect(events.find(e => e instanceof alphaTab.midi.TempoChangeEvent)?.microSecondsPerQuarterNote).toBe(500001)
    expect(events.at(-1)?.tick).toBe(152)
  })

  it('goes at the tempo and meter of MIDI until the file names others', () => {
    const tempo = [0x81, 0x40, 0xff, 0x51, 3, 0x0f, 0x42, 0x40], meter = [0x00, 0xff, 0x58, 4, 3, 2, 24, 8]
    const starts = (setup: readonly number[]) => parseSmfBytes(alphaTab, smf(0, 69, setup)).midiFile.events.flatMap(event =>
      event instanceof alphaTab.midi.TempoChangeEvent ? [[event.tick, event.beatsPerMinute]]
        : event instanceof alphaTab.midi.TimeSignatureEvent ? [[event.tick, `${event.numerator}/${2 ** event.denominatorIndex}`]] : [])
    expect(starts([])).toEqual([[0, 120], [0, '4/4']])
    expect(starts([...tempo, ...meter])).toEqual([[0, 120], [0, '4/4'], [192, 60], [192, '3/4']])
    expect(starts([...meter, 0x00, ...tempo.slice(2)])).toEqual([[0, '3/4'], [0, 60]])
  })

  it('is audible when the file names no instrument', () => {
    expectAudible(render(smf(0, 69)))
  })

  it('is audible on the percussion channel when the file names no kit', () => {
    expectAudible(render(smf(9, 38)))
  })

  it('keeps the instruments of two MIDI ports apart and plays every drum channel on the kit', () => {
    const port = (number: number) => [0x00, 0xff, 0x21, 0x01, number]
    const violin = render(smf(0, 69, [0x00, 0xc0, 40]))
    // Port 0 names a tuba on the same channel number just after the violin.
    const ported = render(smf(0, 69, [...port(1), 0x00, 0xc0, 40, ...port(0), 0x00, 0xc0, 58, ...port(1)]))
    expect(sameSound(ported, violin)).toBe(true)
    expect(sameSound(render(smf(9, 38, port(1))), render(smf(9, 38)))).toBe(true)
  })

  it('plays the drums of a further port with the kit and volume they have there', () => {
    const port = (number: number) => [0x00, 0xff, 0x21, 0x01, number]
    const quietFirst = [0x00, 0xb9, 7, 1, ...port(1)]
    for (const kit of [0, 8, 16, 24, 25, 32, 40, 48, 56]) {
      const named = [0x00, 0xb9, 0, 0, 0x00, 0xc9, kit]
      expect(sameSound(render(smf(9, 38, [...quietFirst, ...named])), render(smf(9, 38, named)))).toBe(true)
    }
  })

  it('draws the pitches of a file, and the drums of no port', () => {
    const port = [0x00, 0xff, 0x21, 0x01, 1]
    const drawn = (bytes: Uint8Array) => parseSmfBytes(alphaTab, bytes).notationAlphaTex
    expect(drawn(smf(0, 69, port))).toContain('A4')
    expect(drawn(smf(9, 38))).toBeNull()
    expect(drawn(smf(9, 38, port))).toBeNull()
  })

  it('plays the channels and ports an edited song adds while its player is open', () => {
    const before = smf(0, 69)
    expect(sameSound(render(smf(1, 69), before), render(smf(1, 69)))).toBe(true)
    const secondPort = smf(0, 69, [0x00, 0xff, 0x21, 0x01, 1])
    expect(sameSound(render(secondPort, before), render(secondPort))).toBe(true)
  })

  it('plays a channel at the General MIDI volume when the file names none', () => {
    const unnamed = render(smf(0, 69))
    expect(sameSound(render(smf(0, 69, [0x00, 0xb0, 7, 100])), unnamed)).toBe(true)
    expect(sameSound(render(smf(0, 69, [0x00, 0xb0, 7, 127])), unnamed)).toBe(false)
  })

  it('returns the expression and the bend at a reset, not the volume and pan', () => {
    const mixed = [0x00, 0xb0, 7, 60, 0x00, 0xb0, 10, 20]
    const moved = [...mixed, 0x00, 0xb0, 11, 30, 0x00, 0xe0, 0, 0]
    const plain = render(smf(0, 69, mixed))
    expect(sameSound(render(smf(0, 69, moved)), plain)).toBe(false)
    expect(sameSound(render(smf(0, 69, [...moved, 0x00, 0xb0, 121, 0])), plain)).toBe(true)
  })

  it('keeps the instrument the file names at the first tick', () => {
    const unnamed = render(smf(0, 69))
    const piano = render(smf(0, 69, [0x00, 0xc0, 0]))
    const violin = render(smf(0, 69, [0x00, 0xc0, 40]))
    expectAudible(violin)
    expect(sameSound(piano, unnamed)).toBe(true)
    expect(sameSound(violin, unnamed)).toBe(false)
  })
})
