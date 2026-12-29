import { describe, expect, it } from 'vitest'
import { playingMidi, readSmf } from './smf'
import { long, meter, midiFile, note, said, tempo } from './test-support/files'

describe('a MIDI file', () => {
  it('reuses only the current complete file and detects in-place changes in a view or its tempo', () => {
    const reader = playingMidi()
    const make = (pitch: number, quarter: number) => midiFile(480, 960, [tempo(0, quarter), ...note(480, 200, pitch)])
    const first = make(60, 500_000)
    const storage = new Uint8Array(first.length + 12)
    const view = storage.subarray(6, -6)
    view.set(first)
    const file = reader.read(view)
    storage[0] = 1
    expect(reader.read(first.slice())).toBe(file)
    view.set(make(63, 500_000))
    expect(reader.read(view).messages[0]?.first).toBe(63)
    view.set(make(63, 600_000))
    const edited = reader.read(view)
    expect(edited.tempos).toEqual([{ tick: 0, quarter: 600_000 }])
    expect(file.messages[0]?.first).toBe(60)
    expect(() => reader.read(view.subarray(0, -1))).toThrow()
    expect(reader.read(view)).toBe(edited)
    expect(playingMidi().read(view)).not.toBe(edited)
    reader.clear()
    expect(reader.read(view)).not.toBe(edited)
    expect(reader.read(first)).toEqual(file)
  })

  it('puts all tracks in one line, and at the same tick the earlier track first', () => {
    const file = readSmf(midiFile(480, 960,
      [said(0, 0xc0, 5), ...note(480, 480, 60)],
      [said(0, 0xff, 0x21, 1, 3), said(0, 0xc9, 1), ...note(480, 100, 40, 90, 9)]))
    expect(file.clock).toEqual({ kind: 'quarter', ticks: 480 })
    expect(file.end).toBe(960)
    expect(file.messages).toEqual([
      { tick: 0, port: 0, status: 0xc0, first: 5, second: 0 },
      { tick: 0, port: 3, status: 0xc9, first: 1, second: 0 },
      { tick: 480, port: 0, status: 0x90, first: 60, second: 100 },
      { tick: 480, port: 3, status: 0x99, first: 40, second: 90 },
      { tick: 580, port: 3, status: 0x89, first: 40, second: 0 },
      { tick: 960, port: 0, status: 0x80, first: 60, second: 0 },
    ])
  })

  it('reads tempos and meters, and leaves out what only a machine is told', () => {
    const file = readSmf(midiFile(96, 400,
      [tempo(0, 500_000), meter(0, 6, 3), said(10, 0xf0, 3, 1, 2, 0xf7), said(20, 0xff, 1, 2, 65, 66), tempo(200, 1_234_567)]))
    expect(file.tempos).toEqual([{ tick: 0, quarter: 500_000 }, { tick: 200, quarter: 1_234_567 }])
    expect(file.meters).toEqual([{ tick: 0, numerator: 6, denominator: 8 }])
    expect(file.messages).toEqual([])
  })

  it('takes the status of the message before where none is written', () => {
    const file = readSmf(midiFile(96, 300, [said(0, 0x91, 60, 100), said(10, 62, 100), said(200, 60, 0)]))
    expect(file.messages.map(({ tick, status, first, second }) => [tick, status, first, second]))
      .toEqual([[0, 0x91, 60, 100], [10, 0x91, 62, 100], [200, 0x91, 60, 0]])
  })

  it('reads long waits between two messages', () => {
    for (const wait of [0, 127, 128, 16_383, 16_384, 2_097_151, 2_097_152, 268_435_455]) {
      expect(long(wait).length).toBeLessThanOrEqual(4)
      expect(readSmf(midiFile(96, wait, [])).end).toBe(wait)
    }
  })

  it('knows files that count in seconds', () => {
    const file = midiFile(0xe728, 100, [])
    expect(readSmf(file).clock).toEqual({ kind: 'second', ticks: 25 * 40 })
    expect(readSmf(midiFile(0xe350, 100, [])).clock).toEqual({ kind: 'second', ticks: (30 / 1.001) * 80 })
  })

  it('refuses what is no MIDI file or is damaged', () => {
    const good = midiFile(480, 960, note(0, 480, 60))
    expect(() => readSmf(new Uint8Array(0))).toThrow('MIDI 파일이 아닙니다')
    expect(() => readSmf(Uint8Array.from([82, 73, 70, 70, ...good.slice(4)]))).toThrow('MIDI 파일이 아닙니다')
    expect(() => readSmf(good.slice(0, -2))).toThrow('끊겼습니다')
    expect(() => readSmf(midiFile(480, 10, [said(0, 60, 100)]))).toThrow('종류가 없습니다')
    expect(() => readSmf(midiFile(480, 10, [said(0, 0x90, 60, 200)]))).toThrow('값이 잘못됐습니다')
    expect(() => readSmf(midiFile(0, 10, []))).toThrow('시간 단위가 0')
    expect(() => readSmf(midiFile(480, 10, [tempo(0, 0)]))).toThrow('빠르기가 0')
    expect(() => readSmf(midiFile(480, 10, [meter(0, 4, 9)]))).toThrow('박자표')
  })
})
