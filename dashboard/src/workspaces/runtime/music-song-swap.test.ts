// @vitest-environment node
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import * as alphaTab from '@coderline/alphatab'
import { expect, it } from 'vitest'
import { parseSmfBytes } from '../../components/common/alphatab-score'
import { studioSynth } from './music-player'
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

/** One track at 480 ticks a quarter and 120 quarters a minute, that ends at a tick. */
function songUntil(end: number, ...events: Event[]): Uint8Array {
  let tick = 0
  const bytes = [...events].sort((a, b) => a[0] - b[0]).flatMap(([at, ...event]) => {
    const delta = length(at - tick)
    tick = at
    return [...delta, ...event]
  })
  bytes.push(...length(end - tick), 0xff, 0x2f, 0)
  return Uint8Array.from([0x4d, 0x54, 0x68, 0x64, 0, 0, 0, 6, 0, 0, 0, 1, 480 >> 8, 480 & 255,
    0x4d, 0x54, 0x72, 0x6b, 0, 0, bytes.length >> 8, bytes.length & 255, ...bytes])
}
const song = (...events: Event[]) => songUntil(1920 * 2, ...events)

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
  const synth = studioSynth(alphaTab, output as unknown as alphaTab.synth.ISynthOutput, 320)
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
        const heard = waiting.splice(0, chunk * 2)
        // With too little to play, the rest is silence.
        samples.push(...heard, ...Array<number>(chunk * 2 - heard.length).fill(0))
        output.samplesPlayed.trigger(heard.length / 2)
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

/** When each sound begins, in seconds. */
const onsets = (samples: readonly number[]) => {
  const loud = samples.flatMap((sample, index) => Math.abs(sample) > 0.1 ? [index / 2 / sampleRate] : [])
  return loud.filter((time, index) => index === 0 || time - loud[index - 1]! > 0.1)
}
const knocks = (...beats: number[]): Event[] => [[0, 0xc0, 115], ...beats.flatMap(beat => note(beat * 480, 40, 0, 76))]

it('repeats a range without a break', () => {
  const { synth, run } = player(song(...knocks(0, 1, 2, 3, 4, 5)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 960, endTick: 1920 }
  const heard = onsets(run(6))
  expect(heard.slice(0, 12)).toEqual(Array.from({ length: 12 }, (_, beat) => expect.closeTo(heard[0]! + beat / 2, 2)))
})

const tempo = (tick: number, bpm: number): Event => {
  const micros = 6e7 / bpm
  return [tick, 0xff, 0x51, 3, micros >> 16, micros >> 8 & 255, micros & 255]
}

it('repeats a range in which the tempo changes', () => {
  const tempos = [tempo(0, 100), tempo(720, 60), tempo(1920, 90)], meter: Event = [0, 0xff, 0x58, 4, 4, 2, 24, 8]
  const { synth, run } = player(song(meter, ...tempos, [0, 0xc0, 115], ...[1440, 1900, 2160].flatMap(tick => note(tick, 20, 0, 76))))
  synth.isLooping = true
  synth.playbackRange = { startTick: 1440, endTick: 2400 }
  const heard = onsets(run(3.2)), lap = [0, 23 / 24, 4 / 3]
  expect(heard).toEqual([...lap, ...lap.map(time => time + 5 / 3)].map(time => expect.closeTo(heard[0]! + time, 2)))
})

it('shows the place in the range that is heard, not the one that is rendered', () => {
  const { synth, run, ahead } = player(song(...knocks(0, 1, 2, 3, 4, 5)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 960, endTick: 1920 }
  ahead(0.3)
  const shown: number[] = []
  synth.positionChanged.on(({ currentTick }) => shown.push(currentTick))
  // Six laps of a second and three quarters of another.
  const played = run(6.75).length / 2 / sampleRate
  expect(Math.min(...shown)).toBeGreaterThanOrEqual(960)
  expect(Math.max(...shown)).toBeLessThanOrEqual(1921)
  expect(Math.abs(shown.at(-1)! - 960 * (1 + played - 6))).toBeLessThan(3)
  // The next lap waits already, and is dropped when the playhead moves.
  synth.tickPosition = 1200
  run(0.1)
  expect(shown.at(-1)! - 1200).toBeGreaterThan(0)
  expect(shown.at(-1)! - 1200).toBeLessThan(200)
})

it.each([[1, 0], [1, 0.3], [0.5, 0.3]])('has no end in a repeated range, at speed %s with %s seconds rendered ahead', (speed, seconds) => {
  const startTick = 480
  const { synth, run, ahead } = player(song([0, 0xc1, 19], ...note(startTick, 3000, 1, 60)))
  synth.playbackSpeed = speed
  synth.isLooping = true
  // The seventh part that is played ends less than a tick before the range does.
  const ticks = Math.ceil(7 * chunk / sampleRate * 960 * speed)
  synth.playbackRange = { startTick, endTick: startTick + ticks }
  ahead(seconds)
  let played = 0
  for (let part = 0; part < 30; part += 1) {
    const heard = run(0.1)
    played += heard.length / 2 / sampleRate
    expect(largest(heard)).toBeGreaterThan(0.01)
    expect(Math.abs(synth.timePosition * 0.96 * speed - startTick - played * 960 * speed % ticks)).toBeLessThan(0.01)
  }
})

it.each([[479, 10], [480, 0]])('plays a note at tick %s of a range of 480 ticks %s times in 10 laps', (tick, times) => {
  // The time of the note is a sum over the event before it, and that of the end is not.
  const { synth, run } = player(song([0, 0xc0, 115], [2, 0xb1, 1, 0], ...note(tick, 40, 0, 76)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 0, endTick: 480 }
  const heard = onsets(run(5.1))
  expect(heard).toEqual(Array.from({ length: times }, (_, lap) => expect.closeTo(heard[0]! + lap / 2, 2)))
})

it.each([
  ['at its end', 0, 0, [0, 0.5, 1.5]],
  ['after the lap that had begun to be rendered', 0.3, 1, [0, 0.5, 1, 1.5, 2.5]],
])('goes on past a range that no longer repeats %s, without a break', (_, seconds, laps, wanted) => {
  const { synth, run, ahead } = player(song(...organ, ...knocks(2, 3, 5)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 960, endTick: 1920 }
  ahead(seconds)
  const before = run(0.8)
  synth.playbackRange = null
  synth.isLooping = false
  const heard = before.concat(run(2)), struck = onsets(heard)
  expect(struck).toEqual(wanted.map(time => expect.closeTo(struck[0]! + time, 2)))
  expect(Math.abs(synth.tickPosition - 960 * (1 + heard.length / 2 / sampleRate - laps))).toBeLessThan(3)
})

it('cuts no note that sounds when a range no longer repeats', () => {
  const { synth, run, ahead } = player(song(...organ, ...knocks(1)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 0, endTick: 960 }
  ahead(0.3)
  run(0.8)
  synth.playbackRange = null
  synth.isLooping = false
  const heard = run(1), part = sampleRate / 10 * 2
  expect(Math.min(...Array.from({ length: 10 }, (_, index) => largest(heard.slice(index * part, (index + 1) * part))))).toBeGreaterThan(0.01)
})

it('ends a note that goes on past the end of a range', () => {
  const { synth, run } = player(song([0, 0xc1, 19], ...note(1440, 960, 1, 60)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 960, endTick: 1920 }
  // The next one is half a second into the lap.
  run(1.3)
  expect(largest(run(0.05))).toBeLessThan(0.001)
})

it('lets a note at the end of a range fade over the start', () => {
  const { synth, run } = player(song([0, 0xc1, 14], ...note(1440, 480, 1, 60)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 960, endTick: 1920 }
  const heard = run(1.2), end = sampleRate * 2
  expect(largest(heard.slice(end - 2000, end))).toBeGreaterThan(0.01)
  expect(largest(heard.slice(end + 2000, end + 6000))).toBeGreaterThan(0.001)
})

it('plays a note at the end of a range though the start is silent', () => {
  const { synth, run } = player(song([0, 0xc0, 115], [0, 0xb0, 7, 0], [600, 0xb0, 7, 127], ...note(959, 40, 0, 76)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 480, endTick: 960 }
  const heard = onsets(run(5.1))
  expect(heard).toEqual(Array.from({ length: 10 }, (_, lap) => expect.closeTo(heard[0]! + lap / 2, 2)))
})

it('leaves out a note that begins before a range in its first lap too', () => {
  const { synth, run } = player(song([0, 0xc0, 115], ...note(719, 40, 0, 76)))
  synth.isLooping = true
  synth.playbackRange = { startTick: 720, endTick: 1200 }
  expect(onsets(run(1.3))).toEqual([])
})

it('ends a note at a move to just after its end', () => {
  const { synth, run } = player(song([0, 0xc1, 19], ...note(0, 1000, 1, 60)))
  expect(largest(run(0.5))).toBeGreaterThan(0.01)
  synth.tickPosition = 1001
  run(0.6)
  expect(largest(run(0.3))).toBeLessThan(1e-3)
})

it('goes on from a place with the levels that are set just before it', () => {
  const ticks = Array.from({ length: 32 }, (_, step) => step * 100 + 101)
  const { synth, run } = player(song([0, 0xc0, 115], ...ticks.flatMap((tick): Event[] =>
    [[tick - 60, 0xb0, 7, 127], [tick - 1, 0xb0, 7, 0], ...note(tick, 30, 0, 76)])))
  const loud = ticks.filter(tick => {
    synth.tickPosition = tick
    return onsets(run(0.03)).length > 0
  })
  expect(loud).toEqual([])
})

it('tunes every lap as its start is', () => {
  // A value counts only after the parameter that it is for, which here comes later.
  const higher: Event[] = [[100, 0xb0, 6, 76], [240, 0xb0, 101, 0], [240, 0xb0, 100, 2], [240, 0xb0, 6, 76]]
  const { synth, run } = player(song([0, 0xc0, 19], ...note(0, 200, 0, 60), ...higher))
  synth.isLooping = true
  synth.playbackRange = { startTick: 0, endTick: 480 }
  const heard = run(1.6).filter((_, index) => index % 2 === 0)
  const waves = (lap: number) => heard.slice((lap / 2 + 0.05) * sampleRate, (lap / 2 + 0.2) * sampleRate)
    .filter((sample, index, part) => index > 0 && sample > 0 !== part[index - 1]! > 0).length
  expect(waves(0)).toBeGreaterThan(50)
  expect([1, 2].map(waves)).toEqual([1, 2].map(() => expect.closeTo(waves(0), -1)))
})

it('begins every lap with the levels of its start', () => {
  const quiet = [[0, 0xb0, 7, 127], [1440, 0xb0, 7, 5], ...knocks(2, 3)] as Event[]
  const { synth, run } = player(song(...quiet))
  synth.isLooping = true
  synth.playbackRange = { startTick: 960, endTick: 1920 }
  const heard = run(3.4), at = (seconds: number) => largest(heard.slice(seconds * sampleRate * 2, (seconds + 0.2) * sampleRate * 2))
  expect([0, 1, 2, 3].map(at)).toEqual(Array.from({ length: 4 }, () => expect.closeTo(at(0), 2)))
  expect(at(1.5)).toBeLessThan(at(1) / 10)
})

/** As `onsets`, for the metronome, which is quieter. */
const clicks = (samples: readonly number[]) => onsets(samples.map(sample => sample * 5))
/** The times of strikes, in beats of so many seconds after the first of them. */
const inBeats = (beats: readonly number[], struck: readonly number[], seconds = 0.5) =>
  beats.map(beat => expect.closeTo(struck[0]! + beat * seconds, 2))

it.each([
  ['a song', null, 0],
  ['a repeated range', { startTick: 960, endTick: 1920 }, 960],
])('counts a bar in, and goes straight on with %s', (_, range, startTick) => {
  const { synth, run } = player(song(...knocks(0, 1, 2, 3, 4, 5)))
  synth.pause()
  synth.playbackRange = range
  synth.isLooping = !!range
  synth.tickPosition = startTick
  synth.countInVolume = 1
  synth.play()
  const place = synth.tickPosition, count = run(1.9)
  // The song stands still while it is counted in.
  expect(synth.tickPosition).toBe(place)
  const samples = count.concat(run(2.7)), heard = clicks(samples), lap = range ? 1 : Infinity
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4, 5, 6, 7, 8, 9], heard))
  // The bar takes two seconds, to the sample.
  expect(synth.timePosition / 1000).toBeCloseTo(startTick / 960 + (samples.length / 2 / sampleRate - 2) % lap, 6)
})

it('counts in again after a pause, in time with the beat it stopped in', () => {
  const { synth, run, ahead } = player(song(...knocks(0, 1, 2, 3, 4, 5)))
  synth.countInVolume = 1
  run(1.2)
  ahead(0.3)
  synth.pause()
  const { tickPosition } = synth
  synth.play()
  // Four clicks, and then the knock of the third beat.
  const heard = clicks(run(2.4))
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4], heard))
  expect(synth.tickPosition).toBeGreaterThan(tickPosition)
})

/** The player of a song while it is counted in at a place, before the second of four clicks. */
function counted(events: Event[], tick = 0, range: alphaTab.synth.PlaybackRange | null = null) {
  const playing = player(song(...events))
  const { synth } = playing
  synth.pause()
  synth.playbackRange = range
  synth.isLooping = !!range
  synth.tickPosition = tick
  synth.countInVolume = 1
  synth.play()
  return { ...playing, count: playing.run(0.3) }
}

it.each([
  ['the song is edited', 0.5, ({ swap }: ReturnType<typeof counted>) => swap(song(...knocks(1, 2)))],
  ['the metronome is switched', 0.5, ({ synth }: ReturnType<typeof counted>) => { synth.metronomeVolume = 1; synth.metronomeVolume = 0 }],
  ['the speed changes', 1, ({ synth }: ReturnType<typeof counted>) => { synth.playbackSpeed = 0.5 }],
  ['the place is given again', 0.5, ({ synth }: ReturnType<typeof counted>) => { synth.tickPosition = 0 }],
  ['a range that begins there repeats, and its end moves', 0.5, ({ synth }: ReturnType<typeof counted>) => {
    synth.isLooping = true
    for (const endTick of [2400, 1920]) synth.playbackRange = { startTick: 0, endTick }
  }],
])('counts on when %s', (_, beat, act) => {
  const playing = counted(knocks(1, 2)), { synth, run } = playing
  act(playing)
  const samples = run(beat * 2)
  expect(synth.tickPosition).toBe(1)
  // Three more clicks, a beat of silence and two knocks.
  const heard = clicks(samples.concat(run(beat * 4)))
  expect(heard).toEqual(inBeats([0, 1, 2, 4, 5], heard, beat))
  expect(synth.tickPosition).toBeGreaterThan(960)
})

it('counts on at another speed when the place is given again', () => {
  const { synth, run } = counted(knocks(1, 2), 480)
  synth.playbackSpeed = 0.5
  synth.tickPosition = 480
  const heard = clicks(run(5.4))
  // Three more clicks and two knocks.
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4], heard, 1))
})

it('counts in from the same place at a speed that was chosen in a pause of the count', () => {
  const { synth, run } = counted(knocks(1, 2), 480)
  synth.pause()
  synth.playbackSpeed = 0.5
  synth.play()
  expect(synth.tickPosition).toBeCloseTo(480, -1)
  // Four clicks and two knocks.
  const heard = clicks(run(5.4))
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4, 5], heard, 1))
})

it('counts in again when the end of the range moves to before what is rendered', () => {
  const { synth, run, ahead } = counted(knocks(0, 0.5, 1), 0, { startTick: 0, endTick: 1920 })
  run(1.4)
  ahead(0.9)
  synth.playbackRange = { startTick: 0, endTick: 480 }
  const heard = clicks(run(2.9))
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4, 4.5, 5, 5.5], heard))
})

it('counts in again when the end of the range moves and a lap of the longer one is rendered', () => {
  const { synth, run, ahead } = counted(knocks(0.375), 0, { startTick: 0, endTick: 240 })
  run(1.4)
  ahead(0.6)
  synth.playbackRange = { startTick: 0, endTick: 120 }
  const heard = clicks(run(3))
  expect(heard).toEqual(inBeats([0, 1, 2, 3], heard))
})

it('ends when an edit leaves nothing after the place that is counted in', () => {
  const { synth, run, ahead, swap } = counted(knocks(6), 2880)
  ahead(0.4)
  swap(songUntil(1920, ...knocks(0)))
  run(1)
  expect(synth.state).toBe(alphaTab.synth.PlayerState.Paused)
})

it('lets the last click sound on over the start of a song that is edited there', () => {
  const [edited, left] = [0, 1].map(() => counted([tempo(0, 121), ...knocks(1)], 1)) as [ReturnType<typeof counted>, ReturnType<typeof counted>]
  expect(difference(edited.run(1.2), left.run(1.2))).toBe(0)
  edited.swap(song(tempo(0, 121), ...knocks(1)))
  const [heard, wanted] = [edited, left].map(({ run }) => run(0.1)) as [number[], number[]]
  expect(largest(wanted)).toBeGreaterThan(0.01)
  expect(difference(heard, wanted)).toBe(0)
})

it('counts in again from the place it is moved to, and tells it', () => {
  const { synth, run } = counted(knocks(2, 3), 960, { startTick: 960, endTick: 1920 })
  const told: number[] = []
  synth.positionChanged.on(({ currentTick }) => { told.push(currentTick) })
  // The song goes on inside of the range.
  synth.tickPosition = 0
  const heard = clicks(run(2.8))
  expect(heard).toEqual([0, 1, 2, 3, 4, 5].map(beat => expect.closeTo(beat / 2, 1)))
  expect(told[5]).toBeGreaterThanOrEqual(960)
  expect(told[5]).toBeLessThanOrEqual(961)
  expect(synth.tickPosition).toBeGreaterThan(1440)
})

it.each(['switched off', 'stopped'])('leaves nothing of the count when it is %s', how => {
  const { synth, run, ahead } = counted(knocks(0, 1, 2, 3))
  ahead(0.3)
  if (how === 'stopped') synth.stop()
  synth.countInVolume = 0
  synth.play()
  expect(clicks(run(1.4))).toEqual([0, 1, 2].map(beat => expect.closeTo(beat / 2, 1)))
})

it('counts only before a song starts, and leaves one that plays alone', () => {
  const { synth, run, ahead } = player(song(...organ, ...knocks(0, 1, 2, 3)))
  synth.countInVolume = 1
  run(0.7)
  ahead(0.3)
  synth.countInVolume = 0
  const heard = run(0.5), part = sampleRate / 10 * 2
  expect(Math.min(...Array.from({ length: 5 }, (_, index) => largest(heard.slice(index * part, (index + 1) * part))))).toBeGreaterThan(0.01)
  synth.countInVolume = 1
  synth.tickPosition = 960
  expect(onsets(run(0.6))).toEqual([0, 0.5].map(time => expect.closeTo(time, 1)))
  expect(synth.tickPosition).toBeGreaterThan(1440)
})

it('counts one bar only when repeat is switched off before the song is heard', () => {
  const { synth, count, run, ahead } = counted(knocks(0, 1, 2), 0, { startTick: 0, endTick: 480 })
  const before = count.concat(run(1.4))
  // The song and its second lap are rendered.
  ahead(0.9)
  synth.playbackRange = null
  synth.isLooping = false
  const heard = clicks(before.concat(run(2.2)))
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4, 5, 6, 7], heard))
})

it('clicks on the beats of a song that changes its tempo between two of them', () => {
  const { synth, run } = player(song(tempo(0, 100), tempo(720, 60), [0, 0xc0, 115], ...note(240, 40, 0, 76), ...note(900, 40, 0, 76)))
  synth.metronomeVolume = 1
  // The second note comes just before the third beat.
  const heard = clicks(run(3.5))
  expect(heard).toEqual([0, 0.3, 0.6, 1.275, 1.4, 2.4, 3.4].map(time => expect.closeTo(heard[0]! + time, 2)))
})

it('clicks in a song of two ports only when it is switched on', () => {
  const port = (number: number): Event => [0, 0xff, 0x21, 1, number]
  const { synth, run } = player(song(port(0), ...knocks(0), port(1), ...note(0, 40, 0, 76)))
  run(0.8)
  expect(largest(run(0.6))).toBeLessThan(1e-3)
  synth.metronomeVolume = 1
  expect(clicks(run(1))).toHaveLength(2)
})

it('clicks on the beats of a meter that begins between two of the one before, and counts it in', () => {
  const events: Event[] = [[720, 0xff, 0x58, 4, 3, 3, 24, 8], ...knocks(1.5)]
  const { synth, run } = player(song(...events))
  synth.metronomeVolume = 1
  const heard = clicks(run(1.4))
  expect(heard).toEqual(inBeats([0, 1, 1.5, 2, 2.5], heard))
  const { count, run: go } = counted(events, 720), counting = clicks(count.concat(go(0.6)))
  expect(counting).toEqual(inBeats([0, 1, 2, 3], counting, 0.25))
})

it('counts in at the tempo and meter of the place, where they change and after a lap that changed them', () => {
  const waltz: Event = [1920, 0xff, 0x58, 4, 3, 2, 24, 8]
  const { synth, run, ahead } = player(song(tempo(0, 120), tempo(1920, 60), waltz, ...knocks(3, 4)))
  synth.countInVolume = 1
  synth.pause()
  synth.tickPosition = 1920
  synth.play()
  let heard = clicks(run(3.5))
  expect(heard).toEqual(inBeats([0, 1, 2, 3], heard, 1))
  synth.pause()
  synth.countInVolume = 0
  synth.isLooping = true
  synth.playbackRange = { startTick: 480, endTick: 1960 }
  synth.play()
  // The next lap is rendered already, up to its start.
  run(1.3)
  ahead(0.3)
  synth.pause()
  synth.countInVolume = 1
  synth.play()
  heard = clicks(run(1.7))
  expect(heard).toEqual(inBeats([0, 1, 2, 3], heard))
})

it('counts in at the tempo of the place when that changes in the rest of its beat', () => {
  // From tick 600 it takes 0.125 seconds to tick 720, and 0.5 more to the third beat.
  const { count, run } = counted([tempo(0, 120), tempo(720, 60), ...knocks(2)], 600)
  const heard = clicks(count.concat(run(2.1)))
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4.5], heard))
})

it('counts in at the tempo of MIDI before the first one that a song names', () => {
  const { count, run } = counted([tempo(960, 60), ...knocks(0, 1, 2, 3)])
  const heard = clicks(count.concat(run(3.9)))
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4, 5, 6, 8], heard))
})

// A tick at 200 beats a minute is less than one step of the render.
it.each([[10, 120], [1, 200]])('counts in the last beat of a song, %s ticks after it began at %s beats a minute, with four whole clicks', (ticks, bpm) => {
  const range = { startTick: 3360, endTick: 3840 }
  const { count, run } = counted([tempo(0, bpm), ...knocks(7)], range.startTick + ticks, range)
  const samples = count.concat(run(60 / bpm * 5 - 0.1)), heard = clicks(samples)
  expect(heard).toEqual(inBeats([0, 1, 2, 3, 4, 5], heard, 60 / bpm))
  const ringing = (at: number) => largest(samples.slice(Math.round((at + 0.015) * sampleRate) * 2, Math.round((at + 0.03) * sampleRate) * 2))
  expect(ringing(heard[3]!)).toBeGreaterThan(ringing(heard[2]!) / 2)
})

it('counts a bar in before the last tick of a song', () => {
  const { synth, count, run } = counted([], 3839)
  const heard = clicks(count.concat(run(1.5)))
  expect(heard).toEqual(inBeats([0, 1, 2, 3], heard))
  run(1)
  expect(synth.state).toBe(alphaTab.synth.PlayerState.Paused)
})

/** The player of knocks and one long note after 0.4 seconds, with 0.3 more rendered, that is told to go at half the speed. */
function slowed(act: (synth: alphaTab.synth.AlphaSynth) => void) {
  const { synth, run, ahead } = player(song(...organ, ...knocks(1, 2, 3)))
  const start = run(0.4).length / 2 / sampleRate
  ahead(0.3)
  act(synth)
  expect(synth.timePosition * 0.5 / 1000).toBeCloseTo(start, 3)
  return { synth, run, start, rendered: start + Math.ceil(0.3 * sampleRate / chunk) * chunk / sampleRate }
}

it('changes the speed after what is rendered, and cuts no note', () => {
  const { synth, run, start, rendered } = slowed(playing => { playing.playbackSpeed = 0.5 })
  const heard = run(2.6), part = sampleRate / 10 * 2
  expect(Math.min(...Array.from({ length: 26 }, (_, index) => largest(heard.slice(index * part, (index + 1) * part))))).toBeGreaterThan(0.01)
  expect(onsets(heard)).toEqual([0.5, rendered + (1 - rendered) * 2, rendered + (1.5 - rendered) * 2].map(time => expect.closeTo(time - start, 2)))
  expect(synth.tickPosition / 960).toBeCloseTo(rendered + (start + heard.length / 2 / sampleRate - rendered) / 2, 2)
})

it('goes on at the speed that was chosen in a pause', () => {
  const { synth, run, start } = slowed(playing => {
    playing.pause()
    playing.playbackSpeed = 0.5
    playing.play()
  })
  const heard = run(2.4)
  expect(onsets(heard)).toEqual([0.5, 1, 1.5].map(time => expect.closeTo((time - start) * 2, 1)))
  expect(synth.tickPosition / 960).toBeCloseTo(start + heard.length / 2 / sampleRate / 2, 2)
})
