import { describe, expect, it } from 'vitest'
import { readSmf, type Tempo } from './smf'
import { instrumentsOf, MESSAGE, songOf, TempoMap, type Line, type Wish } from './song'
import { meter, midiFile, note, said, tempo } from './test-support/files'
import { random } from './test-support/random'

const RATE = 48_000
const plain: Wish = { repeat: null, speed: 100, metronome: false, countIn: false }

const songIn = (bytes: Uint8Array, wish: Partial<Wish> = {}, tick = 0) => {
  const smf = readSmf(bytes)
  const map = new TempoMap(smf.clock, smf.tempos, RATE)
  return { map, song: songOf(1, smf, map, { ...plain, ...wish }, tick) }
}

const heard = ({ time, messages }: Line) =>
  Array.from(time, (at, index) => [at, ...messages.subarray(MESSAGE * index, MESSAGE * (index + 1))])
const clicks = (line: Line, port: number) =>
  heard(line).filter(([, on, status]) => on === port && status === 0x99).map(([at]) => at)

describe('the time of a song', () => {
  it('is two quarters a second where the file names no tempo', () => {
    const map = new TempoMap({ kind: 'quarter', ticks: 480 }, [], RATE)
    expect([0, 480, 960, 1].map(tick => map.frameAt(tick))).toEqual([0, 24_000, 48_000, 50])
  })

  it('adds up all tempos without rounding between them', () => {
    const next = random(7)
    for (let round = 0; round < 200; round++) {
      const ticks = [96, 480, 960, 15_360][next(4)]!
      let tick = 0
      const tempos: Tempo[] = Array.from({ length: next(30) }, () => ({ tick: (tick += next(3) * next(2000)), quarter: 100_000 + next(1_500_000) }))
      const map = new TempoMap({ kind: 'quarter', ticks }, tempos, RATE)
      const asked = Array.from({ length: 20 }, () => next(tick + 5000))
      for (const at of asked) {
        // Microseconds times ticks are whole numbers, so this sum is exact.
        let sum = 0n
        let from = 0
        let quarter = 500_000
        for (const change of tempos) {
          if (change.tick > at) break
          sum += BigInt(change.tick - from) * BigInt(quarter)
          from = change.tick
          quarter = change.quarter
        }
        sum += BigInt(at - from) * BigInt(quarter)
        const exact = Number(sum * BigInt(RATE) * 1000n / (BigInt(ticks) * 1_000_000n)) / 1000
        expect(Math.abs(map.frameAt(at) - exact)).toBeLessThanOrEqual(0.502)
        // A tick that lasts a frame or more is found again.
        if (map.lengthOfTick(at) >= 1) expect(map.tickAt(map.frameAt(at))).toBe(at)
      }
    }
  })

  it('has the tick that sounds at each frame', () => {
    const map = new TempoMap({ kind: 'quarter', ticks: 480 }, [{ tick: 480, quarter: 1_000_000 }], RATE)
    expect([0, 49, 50, 23_999, 24_000, 24_099, 24_100].map(frame => map.tickAt(frame))).toEqual([0, 0, 1, 479, 480, 480, 481])
  })

  it('counts in seconds where the file does', () => {
    const map = new TempoMap({ kind: 'second', ticks: 1000 }, [{ tick: 0, quarter: 250_000 }], RATE)
    expect(map.frameAt(1500)).toBe(72_000)
  })

  it('starts a seconds clock without a phantom frame of count-in', () => {
    const file = midiFile(0xe728, 1000, note(0, 200, 60))
    const { song } = songIn(file, { countIn: true, metronome: true })
    expect(song.countIn.end).toBe(0)
    expect(heard(song.line)).toEqual(heard(songIn(file).song.line))
  })
})

describe('a song', () => {
  it('has its messages at their frames, and hears a note that ends with it', () => {
    const { song } = songIn(midiFile(480, 960, [said(0, 0xc0, 5), ...note(480, 480, 60)]))
    expect(heard(song.line)).toEqual([[0, 0, 0xc0, 5, 0], [24_000, 0, 0x90, 60, 100], [48_000, 0, 0x80, 60, 0]])
    expect(song.line.end).toBe(48_001)
    expect(songIn(midiFile(480, 960, note(0, 100, 60))).song.line.end).toBe(48_000)
  })

  it('repeats a part, even one shorter than a frame', () => {
    const file = midiFile(15_360, 15_360, note(0, 100, 60))
    expect(songIn(file, { repeat: { startTick: 7680, endTick: 15_360 } }).song.repeat).toEqual({ from: 12_000, upto: 24_000 })
    expect(songIn(file, { repeat: { startTick: 0, endTick: 1 } }).song.repeat).toEqual({ from: 0, upto: 2 })
    const short = midiFile(30_000, 30_000, note(0, 100, 60))
    expect(songIn(short, { repeat: { startTick: 4, endTick: 5 } }).song.repeat).toEqual({ from: 3, upto: 4 })
  })

  it('clicks on each beat of each meter, on a port that the song does not use', () => {
    const file = midiFile(480, 480 * 9, [meter(0, 4, 2), meter(480 * 4, 6, 3), said(480 * 8, 0xff, 0x21, 1, 2), ...note(480 * 8, 10, 60)])
    const { song } = songIn(file, { metronome: true })
    const eighths = Array.from({ length: 10 }, (_, count) => 4 * 24_000 + count * 12_000)
    expect(clicks(song.line, 3)).toEqual([0, 24_000, 48_000, 72_000, ...eighths])
    expect(heard(song.line).filter(([, port, status]) => port === 3 && status === 0x89)).toHaveLength(14)
    expect([...song.line.time]).toEqual([...song.line.time].sort((a, b) => a - b))
    // Without the clicks it is the same song.
    const without = songIn(file).song.line
    expect(heard(song.line).filter(([, port]) => port !== 3)).toEqual(heard(without))
  })

  it('keeps both clicks off the recorded ports when the last MIDI port is used', () => {
    const file = midiFile(480, 1920, note(0, 120, 60), [said(0, 0xff, 0x21, 1, 255), ...note(0, 120, 60)])
    const { song } = songIn(file, { countIn: true, metronome: true })
    expect(clicks(song.line, 1)).toEqual([0, 24000, 48000, 72000])
    expect(clicks(song.countIn, 1)).toEqual([0, 24000, 48000, 72000])
    expect(heard(song.line).filter(([, port]) => port !== 1)).toEqual(heard(songIn(file).song.line))
    const full = midiFile(480, 1920, ...Array.from({ length: 256 }, (_, port) =>
      [said(0, 0xff, 0x21, 1, port), ...note(0, 120, 60)]))
    expect(() => songIn(full, { countIn: true })).toThrow(/MIDI/)
    expect(() => songIn(full, { countBetween: true })).not.toThrow()
    expect(() => songIn(full, { countBetween: true, repeat: { startTick: 0, endTick: 120 } })).toThrow(/MIDI/)
    expect(() => songIn(full, { metronome: true })).toThrow(/MIDI/)
    const original = songIn(full).song
    expect(heard(original.line)).toHaveLength(512)
    const muted = songIn(full, { metronome: true, countIn: true, clickVolume: 0, countInBars: 4, visualMetronome: true }).song
    expect(heard(muted.line)).toEqual(heard(original.line))
    expect(instrumentsOf(muted)).toEqual(instrumentsOf(original))
    expect(muted.countIn.messages).toHaveLength(0)
    expect(muted.countIn.end).toBe(8 * RATE)
    expect(muted.countIn.pulses?.at(-1)?.value).toEqual({ counting: true, beat: 4, beats: 4, bar: 4, bars: 4 })
  })

  it('places the click first at a tie, then preserves MIDI order across tracks and a tempo change', () => {
    const file = midiFile(480, 1440,
      [tempo(480, 250_000), said(0, 0xc0, 7), ...note(480, 480, 60)],
      [said(0, 0xff, 0x21, 1, 4), said(480, 0xc1, 5), ...note(480, 480, 60, 73, 1)])
    const { song } = songIn(file, { metronome: true })
    expect(heard(song.line)).toEqual([
      [0, 5, 0x99, 33, 127], [0, 0, 0xc0, 7, 0], [12_000, 5, 0x89, 33, 0],
      [24_000, 5, 0x99, 33, 127], [24_000, 0, 0x90, 60, 100],
      [24_000, 4, 0xc1, 5, 0], [24_000, 4, 0x91, 60, 73], [30_000, 5, 0x89, 33, 0],
      [36_000, 5, 0x99, 33, 127], [36_000, 0, 0x80, 60, 0],
      [36_000, 4, 0x81, 60, 0], [42_000, 5, 0x89, 33, 0],
    ])
    expect(song.line.end).toBe(48_000)
  })

  it('retains the last release even when multiple beats share a frame', () => {
    const file = midiFile(480, 1440, [tempo(0, 5), ...note(1, 1439, 60)])
    const { song } = songIn(file, { metronome: true })
    expect(heard(song.line)).toEqual([
      ...Array(3).fill([0, 1, 0x99, 33, 127]), [0, 0, 0x90, 60, 100],
      ...Array(3).fill([1, 1, 0x89, 33, 0]), [1, 0, 0x80, 60, 0],
    ])
    expect(song.line.end).toBe(2)
  })

  it('counts the loop at its first meter and tempo, independently of the opening seek', () => {
    const file = midiFile(480, 2160, [meter(0, 3, 3), meter(1200, 2, 2), tempo(1200, 1_000_000)])
    const { song } = songIn(file, { repeat: { startTick: 120, endTick: 2160 }, countIn: true,
      countBetween: true, visualMetronome: true }, 1200)
    expect(song.countIn.end).toBe(2 * RATE)
    expect(song.repeat?.between?.end).toBe(3 * RATE / 4)
    expect(song.repeat?.between?.pulses?.map(p => [p.at, p.value.beats])).toEqual([
      [0, 3], [12_000, 3], [24_000, 3],
    ])
    expect(song.line.time).toHaveLength(0)
    expect(song.line.end).toBe(1200 * 50 + 960 * 100)
  })

  it('shares frames between a two-bar count-in, tempo-aware clicks and the visible beat after a pickup', () => {
    const file = midiFile(480, 2160, [meter(0, 3, 3), meter(480, 3, 3), meter(1200, 2, 2), tempo(1200, 1_000_000)])
    const wish = { metronome: true, countIn: true, countInBars: 2, clickVolume: 50, visualMetronome: true }
    const { line, countIn } = songIn(file, wish, 120).song
    expect(countIn.end).toBe(66_000)
    expect(clicks(countIn, 1)).toEqual([0, 12_000, 24_000, 36_000, 48_000, 60_000])
    expect(clicks(line, 1)).toEqual([0, 12_000, 24_000, 36_000, 48_000, 60_000, 108_000])
    for (const part of [line, countIn]) {
      expect(part.pulses?.map(mark => mark.at)).toEqual(clicks(part, 1))
      for (const [, , status, , velocity] of heard(part)) expect(velocity).toBe(status === 0x99 ? 64 : 0)
    }
    expect(line.pulses?.map(({ value }) => [value.beat, value.beats])).toEqual([
      [1, 3], [2, 3], [1, 3], [2, 3], [3, 3], [1, 2], [2, 2],
    ])
    const silent = songIn(file, { ...wish, clickVolume: 0 }, 120).song
    expect(silent.countIn.end).toBe(countIn.end)
    expect(silent.countIn.pulses).toEqual(countIn.pulses)
    expect(silent.line.pulses).toEqual(line.pulses)
    expect(instrumentsOf(silent)).toEqual([])
    const defaults = songIn(file, { metronome: true, countIn: true }).song
    expect(defaults.countIn.end).toBe(36_000)
    expect(defaults.line.pulses).toBeUndefined()
    expect(defaults.countIn.pulses).toBeUndefined()
    expect(defaults.line.messages[3]).toBe(127)
    expect(defaults.countIn.messages[3]).toBe(127)
  })

  it.each([
    { clickVolume: -1 }, { clickVolume: 101 }, { clickVolume: 0.5 }, { clickVolume: NaN },
    { countInBars: 0 }, { countInBars: 5 }, { countInBars: 1.5 }, { countInBars: Infinity },
  ])('rejects invalid metronome settings $0', settings => {
    expect(() => songIn(midiFile(480, 960, []), settings)).toThrow()
  })

  it('clicks where a tempo changes between two beats, and where a meter begins there', () => {
    const pickup = midiFile(480, 1080, [meter(120, 2, 2)])
    const part = songIn(pickup, { metronome: true }).song.line
    expect(heard(part).slice(0, 3).map(([at, , status]) => [at, status])).toEqual([[0, 0x99], [3000, 0x89], [6000, 0x99]])
    const slower = midiFile(480, 480 * 4, [tempo(0, 600_000), tempo(720, 1_000_000), ...note(0, 10, 60)])
    expect(clicks(songIn(slower, { metronome: true }).song.line, 1).map(at => at! / RATE)).toEqual([0, 0.6, 1.4, 2.4])
    const eighths = midiFile(480, 480 * 3, [meter(720, 3, 3), ...note(0, 10, 60)])
    expect(clicks(songIn(eighths, { metronome: true }).song.line, 1).map(at => at! / RATE)).toEqual([0, 0.5, 0.75, 1, 1.25])
    expect(clicks(songIn(eighths, { countIn: true }, 720).song.countIn, 1).map(at => at! / RATE)).toEqual([0, 0.25, 0.5])
  })

  it('counts at the tempo of the place, though it changes within that beat or is not said yet', () => {
    const within = songIn(midiFile(480, 480 * 4, [tempo(720, 1_000_000), ...note(0, 10, 60)]), { countIn: true }, 600)
    expect(clicks(within.song.countIn, 1).map(at => at! / RATE)).toEqual([0, 0.5, 1, 1.5])
    // A quarter into the last beat of the bar.
    expect(within.song.countIn.end / RATE).toBe(1.625)
    const last = songIn(midiFile(480, 480 * 4, [tempo(480, 1_000_000)]), { countIn: true }, 480 * 4 - 1)
    expect(clicks(last.song.countIn, 1).map(at => at! / RATE)).toEqual([0, 1, 2, 3])
    expect(last.song.countIn.end).toBeLessThan(4 * RATE)
  })

  it('counts a bar in, in the meter and the tempo of the place where it begins', () => {
    const file = midiFile(480, 480 * 20, [meter(480 * 8, 3, 2), tempo(480 * 8, 1_000_000), ...note(0, 10, 60)])
    const first = songIn(file, { countIn: true }).song.countIn
    expect(clicks(first, 1)).toEqual([0, 24_000, 48_000, 72_000])
    expect(first.end).toBe(96_000)
    const later = songIn(file, { countIn: true }, 480 * 9).song.countIn
    expect(clicks(later, 1)).toEqual([0, 48_000, 96_000])
    expect(later.end).toBe(144_000)
    // Half a beat after the tenth quarter, the song begins in the middle of the third click's beat.
    const between = songIn(file, { countIn: true }, 480 * 10 + 240).song.countIn
    expect(clicks(between, 1)).toEqual([0, 48_000, 96_000])
    expect(between.end).toBe(120_000)
    expect(songIn(file).song.countIn).toMatchObject({ end: 0 })
  })
})
