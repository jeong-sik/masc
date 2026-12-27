import { expect, it } from 'vitest'
import { backingPath, backingTime, mixBacking, type Backing, type BackingSettings } from './backing'
import { PlayerCore } from './core'
import { readSmf } from './smf'
import { FULL_SPEED, playbackTiming, songOf, type Wish } from './song'
import { Ear } from './test-support/ear'
import { meter, midiFile, smallFont, tempo } from './test-support/files'

const rate = 48_000
const division = rate / 2 // One tick per frame at 120 BPM.
const score = readSmf(midiFile(division, rate * 3, []))
const plain: Wish = { speed: 100, repeat: null, countIn: false, metronome: false }
const elastic: BackingSettings = { mode: 'elastic', cents: 0, pan: 0, inSeconds: 0, outSeconds: 3 }
const tone = (i: number, hz: number) => Math.sin(2 * Math.PI * 440 * i / hz) * 0.25

function recording(sampleRate: number, settings: BackingSettings): Backing {
  const source = Float32Array.from({ length: sampleRate * 3 }, (_, i) => tone(i, sampleRate))
  const clip = { sampleRate, channels: [source, source.map(n => -n)] }
  return { id: 1, clip, settings, points: [{ tick: 0, seconds: 0 }] }
}

function prepare(track: Backing, wish: Partial<Wish> = {}, smf = score) {
  const { map, speed } = playbackTiming(smf, rate, { ...plain, ...wish })
  const path = backingPath(track, smf, map, rate)
  return { audio: { id: track.id, clip: track.clip, gain: 1 }, path, speed }
}

function render({ audio, path, speed }: ReturnType<typeof prepare>, length: number, from = 0, block = length,
  until = Infinity) {
  const left = new Float32Array(length), right = new Float32Array(length)
  for (let i = 0; i < length; i += block) {
    const start = from + i * speed / FULL_SPEED
    mixBacking(audio, path, left, right, i, Math.min(block, length - i), start, speed, until)
  }
  return { left, right }
}

// Measure positive zero-crossings in the actual output, including all splices.
function frequency(data: Float32Array, from: number, until: number): number {
  let first = 0, last = 0, crossings = 0
  for (let i = from + 1; i < until; i++) {
    const a = data[i - 1]!, b = data[i]!
    if (a <= 0 && b > 0) {
      last = i - 1 - a / (b - a)
      if (crossings === 0) first = last
      crossings++
    }
  }
  expect(crossings).toBeGreaterThan(4)
  return rate * (crossings - 1) / (last - first)
}

const cases: { wish: Partial<Wish>; settings: Partial<BackingSettings>; hz: number; sourceRate: number }[] = [
  { wish: { speed: 50 }, settings: { mode: 'tape' }, hz: 220, sourceRate: rate },
  { wish: { speed: 50 }, settings: {}, hz: 440, sourceRate: rate },
  { wish: { speed: 200 }, settings: {}, hz: 440, sourceRate: rate },
  { wish: { speed: 73 }, settings: { cents: 100 }, hz: 466.164, sourceRate: 44_100 },
  { wish: { fixedBpm: 60 }, settings: { cents: 1200 }, hz: 880, sourceRate: rate },
  { wish: { fixedBpm: 240 }, settings: { cents: -1200 }, hz: 220, sourceRate: rate / 2 },
]

it.each(cases)('renders $hz Hz at $wish with $settings from $sourceRate Hz', ({ wish, settings, hz, sourceRate }) => {
  const stream = prepare(recording(sourceRate, { ...elastic, ...settings }), wish)
  const { left, right } = render(stream, rate / 2, 0, 128)
  expect(Math.abs(frequency(left, 0, left.length) - hz)).toBeLessThan(2)
  expect(left.every((sample, i) => sample === -right[i]!)).toBe(true)
  expect(left.some(sample => sample > 0.2)).toBe(true)
})

it('leaves the original samples unchanged at natural speed and pitch', () => {
  for (const settings of [undefined, elastic, { ...elastic, mode: 'tape' as const }]) {
    const track = { ...recording(rate, elastic), settings }
    const audio = track.clip.channels[0]!
    // An isolated impulse catches smearing that a periodic input can hide.
    audio.fill(0, 2_000, 5_000)
    audio[3_000] = 0.75
    const original = audio.slice()
    const { left } = render(prepare(track), 8_000, 0, 117)
    expect(left.every((n, i) => n === original[i])).toBe(true)
    expect(audio.every((n, i) => n === original[i])).toBe(true)
  }
})

it('keeps pitch through a tempo change while the file trim follows the anchors at fixed BPM', () => {
  const smf = readSmf(midiFile(division, rate, [tempo(division, 1_000_000)]))
  const track = recording(rate, { ...elastic, inSeconds: 0.125, outSeconds: 0.75 })
  const points = [{ tick: 0, seconds: 0 }, { tick: division, seconds: 0.25 }]
  const stream = prepare({ ...track, points }, { fixedBpm: 120 }, smf)
  const { left } = render(stream, rate, 0, 91)
  const begin = 12_000, end = 36_000
  expect(backingTime(stream.path, track.clip, begin)).toBeCloseTo(0.125)
  expect(backingTime(stream.path, track.clip, end)).toBeCloseTo(0.75)
  expect(left.subarray(0, begin).every(n => n === 0)).toBe(true)
  expect(left.subarray(end).every(n => n === 0)).toBe(true)
  expect(Math.abs(frequency(left, begin + 100, division - 100) - 440)).toBeLessThan(2)
  expect(Math.abs(frequency(left, division + 100, end - 2_000) - 440)).toBeLessThan(2)
})

it('moves the audible part of a delayed mono recording with the score and preserves its pitch', () => {
  const track = recording(rate, elastic)
  const source = track.clip.channels[0]!
  source.fill(0, 0, rate / 4).fill(0, rate / 2)
  const clip = { sampleRate: rate, channels: [source] }
  const points = [{ tick: 0, seconds: -0.25 }]
  const stream = prepare({ ...track, clip, points }, { speed: 50 })
  // File time 0.25–0.50 s becomes score time 0.50–0.75 s, then 1–1.5 s
  // at half speed. Measure inside each region away from the overlap.
  const { left, right } = render(stream, rate * 2, 0, 257)
  expect(left.subarray(0, 43_200).every(n => n === 0)).toBe(true)
  expect(Math.abs(frequency(left, 52_800, 67_200) - 440)).toBeLessThan(2)
  expect(left.subarray(76_800).every(n => n === 0)).toBe(true)
  expect(left.every((n, i) => n === right[i])).toBe(true)
})

it('isolates simultaneous paths and keeps continuity across arbitrary render block boundaries', () => {
  const stream = prepare(recording(rate, { ...elastic, cents: -37.5 }), { speed: 73 })
  const from = 2_025
  const frames = 18_001
  const reference = render(stream, frames, from).left
  const wrapped = render(stream, frames, from, 127).left
  expect(wrapped.every((n, i) => n === reference[i])).toBe(true)

  const other = { ...stream, path: structuredClone(stream.path) }
  const head = render(stream, 3_217, from).left
  render(other, 1_500, 32_000)
  const tail = render(stream, frames - head.length, from + head.length * stream.speed / FULL_SPEED).left
  expect(tail.every((n, i) => n === reference[i + head.length])).toBe(true)
})

it('drops outgoing audio on a seek, at a speed change and on the last tiny slice', () => {
  const stream = prepare(recording(rate, { ...elastic, cents: 1200 }), { speed: 50 })
  const start = 4_000, end = 8_000
  for (const channel of stream.audio.clip.channels) channel.fill(1).fill(0, start, end)
  expect(render(stream, 1_000).left[0]).toBe(1)
  const quiet = render(stream, 8_000, start, 123, end)
  expect(quiet.left.every(n => n === 0)).toBe(true)
  expect(quiet.right.every(n => n === 0)).toBe(true)
  const last = render(stream, 4, end - 1, 1, end).left
  expect(Array.from(last)).toEqual([0, 0, 0, 0])

  // Speed can change exactly at the expected next frame.
  render(stream, 8_000, 0)
  const changed = { ...stream, speed: 75 }
  const after = render(changed, 1_800, start).left
  const fresh = render({ ...changed, path: structuredClone(stream.path) }, 1_800, start).left
  expect(after.every((n, i) => n === fresh[i])).toBe(true)
})

it('starts after the count-in, stretches just the loop, then returns to the original samples in practice', () => {
  const core = new PlayerCore(new Ear(), rate)
  const smf = readSmf(midiFile(division, rate, [meter(0, 1, 7)]))
  const startTick = 1_500, endTick = 7_500, duration = endTick - startTick
  const wish: Wish = { ...plain, countIn: true, speed: 50, repeat: { startTick, endTick },
    practice: { target: 100, step: 50, repetitions: 1 } }
  const track = recording(rate, elastic)
  for (const channel of track.clip.channels) channel.fill(1, 0, startTick).fill(1, endTick)
  const source = track.clip.channels[0]!
  const { map } = playbackTiming(smf, rate, wish)
  const song = songOf(1, smf, map, wish, startTick)
  core.tell({ kind: 'font', id: 'click', bytes: smallFont([128, 0]) })
  core.tell({ kind: 'instrument', font: 'click', bank: 128, program: 0 })
  while (core.busy) core.render(new Float32Array(128), new Float32Array(128), true)
  core.tell({ kind: 'backing', audio: { id: track.id, clip: track.clip, gain: 1 } })
  core.tell({ kind: 'play', song: { ...song, backing: backingPath(track, smf, map, rate) }, from: startTick })
  const count = 1_500 // One 1/128 beat at half speed.
  const normal = count + 2 * duration
  const left = new Float32Array(normal + 2 * duration)
  core.render(left, new Float32Array(left.length), true)
  expect(left.subarray(0, count).every(n => n === 0)).toBe(true)
  expect(left.subarray(count, normal).every(n => Math.abs(n) <= 0.25)).toBe(true)
  expect(Math.abs(frequency(left, count, normal - 2_000) - 440)).toBeLessThan(2)
  expect(left.subarray(normal).every((n, i) => n === source[startTick + i % duration])).toBe(true)
})
