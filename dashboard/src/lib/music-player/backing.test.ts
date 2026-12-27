import { expect, it } from 'vitest'
import { backingPath, checkBacking, type Backing } from './backing'
import { PlayerCore } from './core'
import { readSmf } from './smf'
import { playbackTiming, songOf, type Wish } from './song'
import { Ear } from './test-support/ear'
import { meter, midiFile, smallFont, tempo } from './test-support/files'

const rate = 48_000
const plain: Wish = { speed: 100, repeat: null, countIn: false, metronome: false }
// At 120 BPM this file advances one tick per frame.
const ticks = 24_000
const file = readSmf(midiFile(ticks, 32, []))
const samples = Float32Array.from({ length: 20 }, (_, i) => i / 32)
const clip = { sampleRate: rate, channels: [samples, samples.map(n => -n)] }
const backing: Backing = { id: 1, clip, points: [{ tick: 0, seconds: 0 }] }

function room() {
  const core = new PlayerCore(new Ear(), rate)
  core.tell({ kind: 'backing', audio: { id: 1, clip, gain: 1 } })
  const read = (size: number) => {
    const left = new Float32Array(size), right = new Float32Array(size)
    core.render(left, right, true)
    // Show the position in the source ramp. No performance notes are mixed in.
    return [left, right].map(channel => Array.from(channel, sample => sample * 32 || 0))
  }
  const play = (input = backing, options: Partial<Wish> = {}, from = 0, smf = file) => {
    const wish = { ...plain, ...options }
    const { map, speed } = playbackTiming(smf, rate, wish)
    const song = songOf(1, smf, map, { ...wish, speed }, from)
    core.tell({ kind: 'play', song: { ...song, backing: backingPath(input, smf, map, rate) }, from: map.frameAt(from) })
  }
  return { core, read, play }
}

it('delays the reference, seeks to a source sample and plays silence after its end', () => {
  const { read, play } = room()
  play({ ...backing, points: [{ tick: 0, seconds: -2 / rate }] })
  expect(read(6)).toEqual([[0, 0, 0, 1, 2, 3], [0, 0, 0, -1, -2, -3]])
  play({ ...backing, points: [{ tick: 0, seconds: 3 / rate }] }, {}, 14)
  expect(read(6)[0]).toEqual([17, 18, 19, 0, 0, 0])
})

it('rejects backwards anchors and points which collapse at triple speed', () => {
  const one = { tick: 1, seconds: 1 / rate }
  expect(() => checkBacking({ ...backing, points: [...backing.points, one, { tick: 3, seconds: 0 }] })).toThrow()
  const map = playbackTiming(file, rate, { ...plain, speed: 300 }).map
  expect(() => backingPath({ ...backing, points: [...backing.points, one] }, file, map, rate)).toThrow()
})

it('uses the file sample rate for a mono source and maps both output channels to its position', () => {
  const { core, read, play } = room()
  const mono = { sampleRate: rate / 2, channels: [samples] }
  core.tell({ kind: 'backing', audio: { id: 1, clip: mono, gain: 1 } })
  play({ ...backing, clip: mono })
  const expected = [0, 0.5, 1, 1.5]
  expect(read(4)).toEqual([expected, expected])
  expect(core.where()?.backing?.seconds).toBeCloseTo(4 / rate, 9)
})

it('keeps the recording silent during the count-in and follows the loop even inside an audio block', () => {
  const { core, read, play } = room()
  core.tell({ kind: 'font', id: 'click', bytes: smallFont([128, 0]) })
  core.tell({ kind: 'instrument', font: 'click', bank: 128, program: 0 })
  while (core.busy) read(128)
  const smf = readSmf(midiFile(ticks, 32, [meter(0, 1, 7)]))
  // A seek just inside a beat leaves one frame in this single-beat count-in.
  play(backing, { countIn: true }, 1, smf)
  expect(read(5)[0]).toEqual([0, 1, 2, 3, 4])
  core.tell({ kind: 'stop' })
  play(backing, { countIn: true, repeat: { startTick: 0, endTick: 4 }, speed: 50,
    practice: { target: 100, step: 50, repetitions: 1 } }, 0, smf)
  // A 1/128 bar at this division lasts 750 source frames.
  expect(read(1500)[0]!.every(value => value === 0)).toBe(true)
  expect(read(14)[0]).toEqual([0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 0, 1, 2, 3, 0, 1])
})

it('interpolates sync points by original elapsed time even on the fixed and accelerated clocks', () => {
  const { read, play } = room()
  const smf = readSmf(midiFile(ticks, 32, [tempo(4, 1_000_000)]))
  const synced = { ...backing, points: [...backing.points, { tick: 8, seconds: 6 / rate }] }
  play(synced, { fixedBpm: 120 }, 0, smf)
  expect(read(11)[0]).toEqual([0, 0.5, 1, 1.5, 2, 3, 4, 5, 6, 8, 10])
  play(synced, { speed: 200 }, 0, smf)
  expect(read(9)[0]).toEqual([0, 1, 2, 3, 4, 5, 6, 8, 10])
})

it('applies live volume, mute, removal, replacement and stop without attaching a stale clock to a new recording', () => {
  const { core, read, play } = room()
  play()
  expect(read(3)[0]).toEqual([0, 1, 2])
  core.tell({ kind: 'backingGain', gain: 0 })
  expect(read(2)[0]).toEqual([0, 0])
  core.tell({ kind: 'backingGain', gain: 0.5 })
  expect(read(2)[0]).toEqual([2.5, 3])
  core.tell({ kind: 'backing', audio: { id: 2, clip, gain: 1 } })
  expect(read(2)[0]).toEqual([0, 0])
  play({ ...backing, id: 2 }, {}, 6)
  expect(read(2)[0]).toEqual([6, 7])
  core.tell({ kind: 'backing', audio: null })
  expect(read(2)[0]).toEqual([0, 0])
  core.tell({ kind: 'backing', audio: { id: 2, clip, gain: 1 } })
  core.tell({ kind: 'stop' })
  expect(read(2)[0]).toEqual([0, 0])
})
