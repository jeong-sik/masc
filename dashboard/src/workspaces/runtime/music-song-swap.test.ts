// @vitest-environment node
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import * as alphaTab from '@coderline/alphatab'
import { expect, it } from 'vitest'
import { parseSmfBytes } from '../../components/common/alphatab-score'
import { swapSong } from './music-song-swap'

const soundFont = new Uint8Array(
  readFileSync(createRequire(import.meta.url).resolve('@coderline/alphatab/soundfont/sonivox.sf2')),
)
const sampleRate = 44100
// One request of the output renders this many frames.
const chunk = 64 * 32

type Event = readonly [tick: number, ...bytes: number[]]
const note = (tick: number, length: number, channel: number, key: number): Event[] =>
  [[tick, 0x90 | channel, key, 90], [tick + length, 0x80 | channel, key, 0]]
const length = (value: number): number[] => (value < 128 ? [value] : [(value >> 7) | 128, value & 127])

/** One track at 480 ticks a quarter and 120 quarters a minute. */
function song(...events: Event[]): Uint8Array {
  let tick = 0
  const bytes = [...events].sort((a, b) => a[0] - b[0]).flatMap(([at, ...event]) => {
    const delta = length(at - tick)
    tick = at
    return [...delta, ...event]
  })
  bytes.push(...length(1920 * 2 - tick), 0xff, 0x2f, 0)
  return Uint8Array.from([0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 480 >> 8, 480 & 255,
    0x4d, 0x54, 0x72, 0x6b, 0, 0, bytes.length >> 8, bytes.length & 255, ...bytes])
}

/** A player over a sink for its samples. `run` plays some seconds of it, `ahead` renders some that are not played yet. */
function player(bytes: Uint8Array) {
  const emitter = () => {
    const listeners = new Set<(value?: unknown) => void>()
    return {
      on: (listener: (value?: unknown) => void) => { listeners.add(listener); return () => listeners.delete(listener) },
      off: (listener: (value?: unknown) => void) => listeners.delete(listener),
      trigger: (value?: unknown) => listeners.forEach(listener => listener(value)),
    }
  }
  let samples: number[] = [], waiting: number[] = []
  const output = {
    ready: emitter(), samplesPlayed: emitter(), sampleRequest: emitter(), sampleRate,
    open() { this.ready.trigger() }, activate() {}, play() {}, pause() {}, destroy() {}, resetSamples() { waiting = [] },
    addSamples(rendered: Float32Array) { waiting.push(...rendered) },
  }
  const synth = new alphaTab.synth.AlphaSynth(output as unknown as alphaTab.synth.ISynthOutput, 320)
  synth.loadSoundFont(soundFont, false)
  synth.loadMidiFile(parseSmfBytes(alphaTab, bytes).midiFile)
  synth.play()
  return {
    synth,
    swap: (edited: Uint8Array) => swapSong(alphaTab, synth, parseSmfBytes(alphaTab, edited).midiFile),
    run(seconds: number): number[] {
      samples = []
      for (let played = 0; played < seconds * sampleRate; played += chunk) {
        output.sampleRequest.trigger()
        samples.push(...waiting.splice(0, chunk * 2))
        output.samplesPlayed.trigger(chunk)
      }
      return samples
    },
    ahead(seconds: number) {
      for (let rendered = 0; rendered < seconds * sampleRate; rendered += chunk) output.sampleRequest.trigger()
    },
  }
}
const largest = (samples: readonly number[]) => samples.reduce((most, sample) => Math.max(most, Math.abs(sample)), 0)
const difference = (a: readonly number[], b: readonly number[]) => {
  expect(a).toHaveLength(b.length)
  return largest(a.map((sample, index) => sample - b[index]!))
}

const organ = [[0, 0xc1, 19], ...note(0, 3800, 1, 60)] as Event[]
const bass = [0, 480, 960, 1440, 1920, 2400, 2880, 3360].flatMap(tick => note(tick, 240, 0, 40))

it('goes on without a break when the same song takes its place', () => {
  const edited = player(song(...organ, ...bass)), left = player(song(...organ, ...bass))
  expect(difference(edited.run(0.7), left.run(0.7))).toBe(0)
  edited.swap(song(...organ, ...bass))
  expect(difference(edited.run(1.6), left.run(1.6))).toBe(0)
})

it('plays the edited song from there on: instruments, levels and notes', () => {
  const plain = song(...organ, ...bass)
  const edited = song([0, 0xb1, 7, 50], [0, 0xb1, 10, 10], ...organ, [0, 0xc0, 33], ...bass, ...note(1200, 240, 2, 76))
  const playing = player(plain), before = player(plain), after = player(edited)
  const together = (seconds: number) => [playing, before, after].map(({ run }) => run(seconds)) as [number[], number[], number[]]
  together(0.6)
  playing.swap(edited)
  // The bass note that sounds keeps its old instrument until it has faded.
  together(0.8)
  let [heard, , wanted] = together(0.8)
  expect(difference(heard, wanted)).toBeLessThan(1e-6)
  // Taken back, the levels are those of the file again.
  playing.swap(plain)
  together(0.8)
  ;[heard, wanted] = together(0.8)
  expect(difference(heard, wanted)).toBeLessThan(1e-6)
  expect(largest(heard)).toBeGreaterThan(0.01)
})

it('ends a note the edit took away, and starts none that is already past', () => {
  const { run, swap } = player(song(...organ))
  expect(largest(run(0.7))).toBeGreaterThan(0.01)
  swap(song(...note(100, 1800, 1, 72)))
  run(0.6)
  expect(largest(run(0.3))).toBeLessThan(1e-3)
})

it('starts a repeated range with the first notes of the edited song', () => {
  const { synth, run, swap } = player(song(...bass))
  synth.isLooping = true
  synth.playbackRange = { startTick: 480, endTick: 960 }
  // Stopped at the start of the range, where the first note has not sounded yet.
  swap(song(...bass.filter(([tick]) => tick < 960), [0, 0xc0, 33]))
  const heard = run(1.2), beat = sampleRate / 2 * 2
  expect(synth.playbackRange).toEqual({ startTick: 480, endTick: 960 })
  expect(largest(heard.slice(0, beat / 4))).toBeGreaterThan(0.01)
  expect(largest(heard.slice(beat, beat + beat / 4))).toBeGreaterThan(0.01)
})

it('silences a track whose key was struck twice', () => {
  // The second strike begins before the first is released.
  const { run, swap } = player(song([0, 0xc1, 19], [0, 0x91, 60, 90], [480, 0x91, 60, 90], [504, 0x81, 60, 0], [3800, 0x81, 60, 0]))
  expect(largest(run(1))).toBeGreaterThan(0.01)
  swap(song([0, 0xc1, 19]))
  run(0.6)
  expect(largest(run(0.3))).toBeLessThan(1e-3)
})

it('is heard in a song that had nothing to play', () => {
  const { run, swap } = player(song())
  run(0.2)
  swap(song([0, 0xc1, 33], ...note(480, 240, 1, 40)))
  expect(largest(run(1))).toBeGreaterThan(0.01)
})

it('goes on after a pause with the edited song, also in what was rendered ahead', () => {
  const { synth, run, ahead, swap } = player(song())
  run(0.6)
  ahead(0.3)
  synth.pause()
  // At 0.7 seconds.
  swap(song(...note(672, 960, 1, 72)))
  synth.play()
  expect(largest(run(0.4))).toBeGreaterThan(0.01)
})

it.each([
  ['in the middle of a song', null],
  ['at the start of a repeated range', { startTick: 960, endTick: 1920 }],
])('keeps no level of the song before after a pause %s', (_place, range) => {
  const plain = song(...organ, ...bass)
  const { synth, run, swap } = player(song([0, 0xb0, 7, 20], [0, 0xb0, 10, 0], ...organ, ...bass)), left = player(plain)
  synth.playbackRange = left.synth.playbackRange = range
  run(0.6)
  synth.pause()
  if (range) synth.tickPosition = range.startTick
  swap(plain)
  expect(synth.playbackRange).toEqual(range)
  left.synth.timePosition = synth.timePosition
  synth.play()
  const heard = run(0.8)
  expect(largest(heard)).toBeGreaterThan(0.01)
  expect(difference(heard, left.run(0.8))).toBe(0)
})

it.each(['while it plays', 'in a pause'])('plays a note put exactly where the song was moved to %s', when => {
  // Events that make no sound, so that the time of a beat is the sum of many steps.
  const steps: Event[] = Array.from({ length: 270 }, (_, step) => [step * 7, 0xb1, 1, 0])
  const { synth, run, swap } = player(song(...steps))
  const missed = Array.from({ length: 32 }, (_, step) => step * 60).filter(tick => {
    if (when === 'in a pause') synth.pause()
    synth.tickPosition = tick
    swap(song(...steps, ...note(tick, 30, 1, 72)))
    if (when === 'in a pause') synth.play()
    const heard = largest(run(0.1)) > 0.01
    swap(song(...steps))
    run(0.5)
    return !heard
  })
  expect(missed).toEqual([])
})
