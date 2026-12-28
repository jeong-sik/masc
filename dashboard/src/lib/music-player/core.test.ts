import { describe, expect, it } from 'vitest'
import { PlayerCore } from './core'
import { readSmf } from './smf'
import { instrumentsOf, songOf, TempoMap, type Pulse, type Song, type Wish } from './song'
import { Ear } from './test-support/ear'
import { meter, midiFile, note, said, smallFont, type Said } from './test-support/files'
import { random } from './test-support/random'

const RATE = 48_000
/** Ticks of 50 frames each. */
const TICKS = 480
const FRAMES_IN_TICK = 50
/** What an audio thread asks for at once. */
const QUANTUM = 128
const plain: Wish = { repeat: null, speed: 100, metronome: false, countIn: false }
const FONT = smallFont([0, 0], [0, 7], [128, 0])

let songs = 0
function songIn(end: number, events: readonly Said[], wish: Partial<Wish> = {}, tick = 0): Song {
  const smf = readSmf(midiFile(TICKS, end, events))
  songs += 1
  return songOf(songs, smf, new TempoMap(smf.clock, smf.tempos, RATE), { ...plain, ...wish }, tick)
}

class Room {
  readonly ear = new Ear()
  private start = 0
  readonly pulses: Array<{ at: number; song: number; value: Pulse }> = []
  readonly core = new PlayerCore(this.ear, RATE, (song, offset, value) => {
    this.pulses.push({ song, at: this.start + offset, value })
  })
  readonly ended: number[] = []
  private readonly left = new Float32Array(QUANTUM)
  private readonly right = new Float32Array(QUANTUM)

  constructor() {
    this.core.tell({ kind: 'font', id: 'small', bytes: FONT })
    for (const [bank, program] of [[0, 0], [0, 7], [128, 0]] as const) {
      this.core.tell({ kind: 'instrument', font: 'small', bank, program })
    }
  }

  turn(): void {
    this.start = this.ear.frame
    if (this.core.render(this.left, this.right, true) !== null) this.ended.push(this.ear.frame)
  }

  /** Until all that was asked for is heard. */
  settle(): void {
    for (let turns = 0; this.core.busy; turns++) {
      if (turns > 10_000) throw new Error('it is never ready')
      this.turn()
    }
  }

  /** Until the song that plays has reached a frame. */
  reach(frame: number): void {
    while (this.core.playing && (this.core.where()?.frame ?? 0) < frame) this.turn()
  }

  play(song: Song, tick = 0): void {
    this.core.tell({ kind: 'play', song, from: tick * FRAMES_IN_TICK })
  }

  /** The key that was struck and the frame, from `since` on. */
  struck(since = 0): Array<readonly [key: number, at: number]> {
    return this.ear.struck.slice(since).map(({ key, at }) => [key, at])
  }
}

/** The frame at which the first song begins to sound. */
function begun(room: Room): number {
  while (!room.core.playing) {
    room.turn()
    if (room.core.playing) return room.ear.frame - QUANTUM
  }
  return room.ear.frame
}

describe('a song in the audio thread', () => {
  it('shows each pulse at the frame of its click through two count-in bars, meter changes and a loop', () => {
    const room = new Room()
    const song = songIn(240, [meter(0, 3, 5), meter(120, 1, 5)], {
      countIn: true, countInBars: 2, metronome: true, visualMetronome: true, speed: 75,
      repeat: { startTick: 0, endTick: 240 },
    })
    room.play(song)
    const start = begun(room)
    while (room.ear.frame < start + 49_000) room.turn()
    expect(room.pulses.map(p => p.at)).toEqual(room.struck().map(([, at]) => at))
    expect(room.pulses.map(p => p.at - start)).toEqual(Array.from({ length: 13 }, (_, i) => i * 4000))
    expect(room.pulses.slice(0, 6).map(p => p.value)).toEqual([1, 2].flatMap(bar =>
      [1, 2, 3].map(beat => ({ counting: true, beat, beats: 3, bar, bars: 2 }))))
    expect(room.pulses.slice(6).map(p => p.value)).toEqual([
      [1, 3], [2, 3], [1, 1], [1, 1], [1, 3], [2, 3], [1, 1],
    ].map(([beat, beats]) => ({ counting: false, beat, beats })))
  })

  it('marks a seek into a beat and every fractional wrap inside it without retriggering on an edit', () => {
    const room = new Room()
    const wish = { repeat: { startTick: 7, endTick: 20 }, visualMetronome: true, speed: 73 }
    const first = songIn(TICKS, [meter(0, 1, 2)], wish)
    room.play(first, 7)
    const start = begun(room)
    const next = songIn(TICKS, [meter(0, 1, 2)], { ...wish, clickVolume: 30 })
    room.core.tell({ kind: 'change', song: next })
    while (room.ear.frame < start + 2000) room.turn()
    expect(room.pulses.map(p => p.song)).toEqual([first.id, next.id, next.id])
    expect(room.pulses.map(p => p.at - start)).toEqual([0, 891, 1781])
    expect(room.struck()).toEqual([])
  })

  it.each([true, false])('restores a beat only on the audible replacement after hiding the pulse (queued: %s)', queued => {
    const room = new Room()
    const visible = { visualMetronome: true }
    const first = songIn(TICKS, [], visible)
    room.play(first)
    const start = begun(room)
    room.core.tell({ kind: 'change', song: songIn(TICKS, []) })
    if (!queued) room.turn()
    room.core.tell({ kind: 'change', song: songIn(TICKS, [], visible) })
    const replacement = songIn(TICKS, [], { ...visible, clickVolume: 20 })
    room.core.tell({ kind: 'change', song: replacement })
    room.settle()
    expect(room.core.where()?.song).toBe(replacement.id)
    const takeover = room.ear.frame - QUANTUM
    expect(takeover).toBeGreaterThan(start + QUANTUM)
    room.core.tell({ kind: 'change', song: songIn(TICKS, [], visible) })
    room.settle()
    const beat = { counting: false, beat: 1, beats: 4 }
    expect(room.pulses).toEqual([
      { song: first.id, at: start, value: beat },
      { song: replacement.id, at: takeover, value: beat },
    ])
    expect(room.struck()).toEqual([])
  })

  it('strikes and lets go of each key at its frame, and says when it is over', () => {
    const room = new Room()
    room.play(songIn(100, [...note(0, 20, 60), ...note(33, 10, 62), ...note(33, 40, 64)]))
    const start = begun(room)
    room.reach(43 * FRAMES_IN_TICK + QUANTUM)
    expect(room.ear.keys()).toEqual(['0/64/100'])
    while (room.core.playing) room.turn()
    expect(room.struck()).toEqual([[60, start], [62, start + 1650], [64, start + 1650]])
    expect(room.ended).toEqual([Math.ceil(5000 / QUANTUM) * QUANTUM + start])
    expect(room.ear.held.size).toBe(0)
    expect(room.core.where()).toBeNull()
  })

  it('never makes more than one block of the stages at once', () => {
    const room = new Room()
    room.play(songIn(50, note(3, 20, 60)))
    begun(room)
    while (room.core.playing) room.turn()
    expect(Math.max(...room.ear.blocks)).toBe(64)
  })

  it('begins in the middle with the settings of the way there, and strikes no key again', () => {
    const room = new Room()
    room.play(songIn(100, [said(0, 0xc0, 7), said(0, 0xb0, 7, 33), ...note(10, 50, 60), said(20, 0xb0, 7, 44), ...note(50, 10, 62)]), 30)
    const start = begun(room)
    expect(room.core.where()?.frame).toBe(30 * FRAMES_IN_TICK + QUANTUM)
    expect(room.ear.lines.get(0)).toContain('"7=44"')
    room.reach(60 * FRAMES_IN_TICK)
    expect(room.struck()).toEqual([[62, start + 1000]])
  })

  it.each([1, TICKS / 4, TICKS / 2])('counts a shortened final beat before starting %i ticks into a beat', offset => {
    const room = new Room()
    const from = TICKS + offset, beat = TICKS * FRAMES_IN_TICK
    room.play(songIn(2 * TICKS, note(from, 10, 60), { countIn: true }, from), from)
    const start = begun(room)
    room.reach(from * FRAMES_IN_TICK + QUANTUM)
    expect(room.struck()).toEqual([
      [33, start], [33, start + beat], [33, start + 2 * beat], [33, start + 3 * beat],
      [60, start + 3 * beat + offset * FRAMES_IN_TICK],
    ])
  })

  it('counts a bar in, and stands still meanwhile', () => {
    const room = new Room()
    room.play(songIn(2 * TICKS, note(TICKS, 10, 60), { countIn: true }, TICKS), TICKS)
    const start = begun(room)
    const beat = TICKS * FRAMES_IN_TICK
    expect(room.core.where()).toEqual({ song: songs, frame: null })
    while (room.core.where()?.frame === null) room.turn()
    room.turn()
    expect(room.struck()).toEqual([...[0, 1, 2, 3].map(count => [33, start + count * beat]), [60, start + 4 * beat]])
  })

  it('changes speed after complete passes, including a final step shorter than the others', () => {
    const room = new Room()
    room.play(songIn(100, note(20, 1, 60), {
      repeat: { startTick: 20, endTick: 56 }, speed: 50,
      practice: { target: 90, step: 25, repetitions: 2 },
    }), 20)
    const start = begun(room)
    while (room.ear.frame < start + 16_100) room.turn()
    // The same 1800-frame section at 50, 75 and 90 percent. None of
    // the changes need to wait for the next audio buffer or page repaint.
    expect(room.ear.struck.map(hit => hit.at - start)).toEqual([0, 3600, 7200, 9600, 12_000, 14_000, 16_000])
    expect(room.core.where()?.practice?.speed).toBe(90)
  })

  it('handles more than one pace change in a single audio buffer', () => {
    const room = new Room()
    room.play(songIn(4, note(0, 1, 60), {
      repeat: { startTick: 0, endTick: 1 }, speed: 95,
      practice: { target: 100, step: 3, repetitions: 1 },
    }))
    const start = begun(room)
    expect(room.ear.struck.map(hit => hit.at - start)).toEqual([0, 53, 104])
    expect(room.core.where()?.practice?.speed).toBe(100)
  })

  it('keeps the remainder of a frame when slowing down across a repeat boundary', () => {
    const room = new Room()
    room.play(songIn(100, note(0, 1, 60), {
      repeat: { startTick: 0, endTick: 11 }, speed: 80,
      practice: { target: 40, step: 25, repetitions: 1 },
    }))
    const start = begun(room)
    while (room.ear.frame < start + 4500) room.turn()
    // At 80% the first 688 frames carry 40 hundredths into the next pass.
    expect(room.ear.struck.map(hit => hit.at - start)).toEqual([0, 688, 1688, 3062, 4437])
  })

  it('ignores a partial first pass and keeps the pace when a track changes', () => {
    const room = new Room()
    const how = { repeat: { startTick: 20, endTick: 40 }, speed: 50,
      practice: { target: 100, step: 50, repetitions: 1 } }
    room.play(songIn(100, note(20, 1, 60), how), 24)
    const start = begun(room)
    while (room.ear.frame < start + 3800) room.turn()
    room.core.tell({ kind: 'change', song: songIn(100, note(20, 1, 62), how) })
    while (room.ear.frame < start + 6000) room.turn()
    expect(room.ear.struck.map(({ key, at }) => [key, at - start])).toEqual([
      [60, 1600], [60, 3600], [62, 4600], [62, 5600],
    ])
  })

  it('counts in once and keeps clicks on the first beat of each pass as the pace changes', () => {
    const room = new Room()
    room.play(songIn(2 * TICKS, [meter(0, 1, 2), ...note(0, 10, 60)], {
      repeat: { startTick: 0, endTick: TICKS }, countIn: true, metronome: true, speed: 50,
      practice: { target: 100, step: 50, repetitions: 1 },
    }))
    const start = begun(room)
    while (room.ear.frame < start + 120_100) room.turn()
    const onsets = (key: number) => room.ear.struck.filter(hit => hit.key === key).map(hit => hit.at - start)
    expect(onsets(33)).toEqual([0, 48_000, 96_000, 120_000])
    expect(onsets(60)).toEqual([48_000, 96_000, 120_000])
  })

  it.each([0, 65])('counts full bars between fractional passes without moving the onsets at volume %s', clickVolume => {
    const room = new Room()
    const song = songIn(120, [meter(0, 1, 7), ...note(1, 2, 60), ...note(5, 5, 64)], {
      repeat: { startTick: 1, endTick: 5 }, countBetween: true, countInBars: 2, visualMetronome: true,
      speed: 73, clickVolume,
    })
    expect(song.countIn.end).toBe(0)
    expect(instrumentsOf(song).some(({ bank }) => bank === 128)).toBe(clickVolume !== 0)
    room.play(song, 1)
    const start = begun(room)
    // Four ticks take 200 frames. Two bars of 1/128 take 2 × 750 frames.
    // Round the total elapsed time only once, as if playing one long line.
    const at = (pass: number, offset: number) => start + Math.ceil((pass * 1700 + offset) * 100 / 73)
    const passes = Array.from({ length: 10 }, (_, index) => index)
    while (room.ear.frame < at(9, 950) + 1) room.turn()
    const attacks = passes.map(n => at(n, 0))
    const counts = passes.flatMap(n => [at(n, 200), at(n, 950)])
    expect(room.struck().filter(([key]) => key !== 33)).toEqual(attacks.map(t => [60, t]))
    expect(room.struck().filter(([key]) => key === 33)).toEqual(clickVolume ? counts.map(t => [33, t]) : [])
    expect(room.pulses.filter(p => !p.value.counting).map(p => p.at)).toEqual(attacks)
    expect(room.pulses.filter(p => p.value.counting).map(p => p.at)).toEqual(counts)
    expect(room.core.where()?.frame).toBe(FRAMES_IN_TICK)
  })

  it('takes the next training speed before the first click, starting from a partial pass', () => {
    const room = new Room()
    room.play(songIn(160, [meter(0, 1, 7), ...note(0, 1, 60), meter(10, 2, 6)], {
      repeat: { startTick: 0, endTick: 20 }, countBetween: true, speed: 50,
      practice: { target: 100, step: 50, repetitions: 1 }, visualMetronome: true,
    }, 10), 10)
    const start = begun(room)
    // A half pass takes 1000 frames at 50%, then 1500 to count and 2000 to play.
    // Only now does the next count run at 100%, taking 750 frames.
    while (room.ear.frame < start + 5300) room.turn()
    expect(room.struck().map(([key, frame]) => [key, frame - start])).toEqual([
      [33, 1000], [60, 2500], [33, 4500], [60, 5250],
    ])
    expect(room.pulses.filter(p => p.value.counting).map(p => [p.at - start, p.value.beats]))
      .toEqual([[1000, 1], [4500, 1]])
    expect(room.core.where()?.practice).toEqual({ speed: 100, pass: 1 })
  })

  it('silences held notes and remembers the musical start when the loop is removed during a count', () => {
    const room = new Room()
    const events = [meter(0, 1, 7), ...note(2, 30, 66), ...note(8, 5, 72)]
    room.play(songIn(60, events, {
      repeat: { startTick: 2, endTick: 6 }, countBetween: true, clickVolume: 0,
    }), 2)
    const start = begun(room)
    expect(room.ear.keys()).toEqual(['0/66/100'])
    room.turn()
    expect(room.ear.keys()).toEqual([])
    expect(room.core.where()?.frame).toBe(100)
    room.core.tell({ kind: 'change', song: songIn(60, events) })
    room.settle()
    expect(room.ear.keys()).toEqual(['0/66/100'])
    const [, resume] = room.struck()[1]!
    expect(resume).toBeGreaterThanOrEqual(start + 200)
    while (room.ear.frame < resume + 320) room.turn()
    expect(room.struck()).toEqual([[66, start], [66, resume], [72, resume + 300]])
  })

  it('goes back to the start of the repeated part, and makes it what it was there', () => {
    const room = new Room()
    room.play(songIn(100, [
      said(0, 0xb0, 7, 50), ...note(0, 40, 60), ...note(25, 10, 62), said(30, 0xb0, 7, 90), ...note(35, 60, 64),
    ], { repeat: { startTick: 20, endTick: 50 } }))
    // It begins there too, although it was to begin at the start of the song.
    const start = begun(room) - 20 * FRAMES_IN_TICK
    const at = (tick: number) => start + tick * FRAMES_IN_TICK
    expect(room.ear.lines.get(0)).toContain('"7=50"')
    while (room.ear.frame < at(50)) room.turn()
    // It is at tick 20 again, and the key that was struck before the part is up by now.
    expect(room.ear.keys()).toEqual([])
    expect(room.ear.lines.get(0)).toContain('"7=50"')
    while (room.ear.frame < at(100)) room.turn()
    expect(room.struck()).toEqual([
      [62, at(25)], [64, at(35)], [62, at(55)], [64, at(65)], [62, at(85)], [64, at(95)],
    ])
    expect(room.ended).toEqual([])
  })

  it('lets go of a note that is taken out of the song while it sounds', () => {
    const room = new Room()
    room.play(songIn(400, [...note(0, 5, 60), ...note(10, 300, 62), ...note(350, 5, 64)]))
    begun(room)
    room.reach(20 * FRAMES_IN_TICK)
    expect(room.ear.keys()).toEqual(['0/62/100'])
    room.core.tell({ kind: 'change', song: songIn(400, [...note(0, 5, 60), ...note(350, 5, 64)]) })
    room.settle()
    expect(room.ear.keys()).toEqual([])
    while (room.core.playing) room.turn()
    expect(room.struck().map(([key]) => key)).toEqual([60, 62, 64])
  })

  it('keeps a note that sounds in both songs', () => {
    const room = new Room()
    room.play(songIn(400, [...note(0, 5, 60), ...note(10, 300, 62)]))
    begun(room)
    room.reach(20 * FRAMES_IN_TICK)
    const [number] = [...room.ear.held.keys()]
    room.core.tell({ kind: 'change', song: songIn(400, [...note(0, 5, 72), ...note(10, 100, 62), ...note(50, 5, 64)]) })
    room.settle()
    expect([...room.ear.held.keys()]).toEqual([number])
    expect(room.struck()).toHaveLength(2)
    room.reach(112 * FRAMES_IN_TICK)
    expect(room.ear.keys()).toEqual([])
  })

  it('plays only the last of many changes', () => {
    const room = new Room()
    room.play(songIn(400, note(0, 300, 60)))
    begun(room)
    for (let key = 61; key < 80; key++) room.core.tell({ kind: 'change', song: songIn(400, [...note(0, 300, 60), ...note(200, 10, key)]) })
    room.settle()
    expect(room.core.where()?.song).toBe(songs)
    while (room.core.playing) room.turn()
    expect(room.struck().map(([key]) => key)).toEqual([60, 79])
  })

  it('stops at once, and a song that was on its way is not played', () => {
    const room = new Room()
    room.play(songIn(400, note(0, 300, 60)))
    begun(room)
    room.core.tell({ kind: 'change', song: songIn(400, note(0, 300, 62)) })
    room.core.tell({ kind: 'stop' })
    expect(room.ear.held.size).toBe(0)
    room.settle()
    room.turn()
    expect([room.core.playing, room.struck().length, room.ended]).toEqual([false, 1, []])
  })

  it('ends when a changed song is over before the place that plays', () => {
    const room = new Room()
    room.play(songIn(400, [...note(0, 300, 60), ...note(350, 5, 62)]))
    begun(room)
    room.reach(200 * FRAMES_IN_TICK)
    room.core.tell({ kind: 'change', song: songIn(100, note(0, 50, 60)) })
    room.settle()
    room.turn()
    expect([room.core.playing, room.ended.length, room.ear.held.size, room.struck().length]).toEqual([false, 1, 0, 1])
  })

  it('goes on in a song that had nothing to play', () => {
    const room = new Room()
    room.play(songIn(400, []))
    const start = begun(room)
    room.reach(20 * FRAMES_IN_TICK)
    room.core.tell({ kind: 'change', song: songIn(400, note(100, 10, 60)) })
    while (room.core.playing) room.turn()
    expect(room.struck()).toEqual([[60, start + 100 * FRAMES_IN_TICK]])
  })

  it('lets go of a key that was struck again before it was let go', () => {
    const room = new Room()
    room.play(songIn(400, [said(0, 0x90, 60, 90), said(10, 0x90, 60, 90), said(12, 0x80, 60, 0), said(380, 0x80, 60, 0)]))
    begun(room)
    room.reach(20 * FRAMES_IN_TICK)
    room.core.tell({ kind: 'change', song: songIn(400, []) })
    room.settle()
    expect(room.ear.keys()).toEqual([])
  })

  it('repeats the last tick of a part, and not the one after it', () => {
    const room = new Room()
    room.play(songIn(200, [...note(99, 40, 60), ...note(100, 10, 62)], { repeat: { startTick: 0, endTick: 100 } }))
    const start = begun(room)
    while (room.ear.frame < start + 1000 * FRAMES_IN_TICK) room.turn()
    expect(room.struck()).toEqual(Array.from({ length: 10 }, (_, lap) => [60, start + (lap * 100 + 99) * FRAMES_IN_TICK]))
  })

  it('goes on past the end of a part that no longer repeats, and cuts no note', () => {
    const room = new Room()
    const events = [...note(0, 390, 60), ...note(150, 10, 62)]
    room.play(songIn(400, events, { repeat: { startTick: 0, endTick: 100 } }))
    const start = begun(room)
    room.reach(50 * FRAMES_IN_TICK)
    room.core.tell({ kind: 'change', song: songIn(400, events) })
    while (room.core.playing) room.turn()
    expect(room.struck()).toEqual([[60, start], [62, start + 150 * FRAMES_IN_TICK]])
  })

  describe('while a bar is counted', () => {
    const beat = TICKS * FRAMES_IN_TICK
    const events = note(0, 10, 60)
    /** Into the second beat of the bar. */
    function counted() {
      const room = new Room()
      room.play(songIn(2 * TICKS, events, { countIn: true }))
      const start = begun(room)
      while (room.ear.frame < start + 1.5 * beat) room.turn()
      return { room, start }
    }
    const since = ({ room, start }: ReturnType<typeof counted>) => room.struck().map(([key, at]) => [key, (at - start) / beat])

    it('counts on when the song is changed', () => {
      const one = counted()
      one.room.core.tell({ kind: 'change', song: songIn(2 * TICKS, [...note(0, 10, 72), ...note(TICKS, 10, 74)], { countIn: true, metronome: true }) })
      while (one.room.core.playing) one.room.turn()
      const [clicks, notes] = [since(one).filter(([key]) => key === 33), since(one).filter(([key]) => key !== 33)]
      expect(clicks.map(([, at]) => at)).toEqual([0, 1, 2, 3, 4, 5])
      expect(notes).toEqual([[72, 4], [74, 5]])
    })

    it('counts on at another speed', () => {
      const one = counted()
      one.room.core.tell({ kind: 'change', song: songIn(2 * TICKS, events, { countIn: true, speed: 50 }) })
      while (one.room.core.playing) one.room.turn()
      const struck = since(one)
      expect(struck.map(([key]) => key)).toEqual([33, 33, 33, 33, 60])
      const [, , third, fourth, first] = struck.map(([, at]) => at!)
      expect([fourth! - third!, first! - fourth!]).toEqual([2, 2])
    })

    it('begins with the song when the count is switched off', () => {
      const one = counted()
      one.room.core.tell({ kind: 'change', song: songIn(2 * TICKS, events) })
      one.room.settle()
      for (let turns = 0; turns < 20; turns++) one.room.turn()
      expect(since(one).map(([key]) => key)).toEqual([33, 33, 60])
    })
  })

  it('refuses an instrument that was not brought', () => {
    const room = new Room()
    room.play(songIn(100, [said(0, 0xc0, 9), ...note(0, 10, 60)]))
    expect(() => begun(room)).toThrow('bank 0, program 9 is not prepared')
  })

  it('asks for each instrument of a song once', () => {
    const song = songIn(100, [
      said(0, 0xc0, 7), ...note(0, 5, 60), ...note(1, 5, 61), said(8, 0xc0, 0), ...note(8, 5, 60), said(20, 0xc0, 7), ...note(20, 5, 60),
      ...note(30, 5, 36, 100, 9),
    ])
    expect(instrumentsOf(song)).toEqual(expect.arrayContaining([
      { bank: 0, program: 7 }, { bank: 0, program: 0 }, { bank: 128, program: 0 },
    ]))
    expect(instrumentsOf(song)).toHaveLength(3)
  })
})

// ---- Any change of any song ----

interface Written {
  readonly tick: number
  readonly length: number
  readonly key: number
  readonly velocity: number
}

const END = 600

/** A key is never struck while it is down, so what is held is easy to say. */
function written(next: (below: number) => number, count: number, from: readonly Written[] = []): Written[] {
  const notes = [...from]
  for (let i = 0; i < count; i++) {
    const added = { tick: next(END - 40), length: 1 + next(200), key: 40 + next(40), velocity: 1 + next(127) }
    const { tick, length, key } = added
    if (notes.every(other => other.key !== key || tick + length < other.tick || other.tick + other.length < tick)) notes.push(added)
  }
  return notes
}

const eventsOf = (notes: readonly Written[], volumes: readonly (readonly [number, number])[]) => [
  ...volumes.map(([tick, value]) => said(tick, 0xb0, 7, value)),
  ...notes.flatMap(({ tick, length, key, velocity }) => note(tick, Math.min(length, END - tick), key, velocity)),
]

/** Which keys are struck from a frame of the song on, and how many frames later, without the audio thread. */
function strikes(notes: readonly Written[], { repeat, speed }: Song, frame: number, frames: number): Array<[key: number, at: number]> {
  const inOrder = [...notes].sort((a, b) => a.tick - b.tick)
  const found: Array<[number, number]> = []
  const end = repeat?.upto ?? END * FRAMES_IN_TICK
  for (let from = frame, passed = 0; passed < frames;) {
    for (const { tick, key } of inOrder) {
      const time = tick * FRAMES_IN_TICK
      if (time >= from && time < end) found.push([key, passed + ((time - from) * 100) / speed])
    }
    if (repeat === null) break
    passed += ((end - from) * 100) / speed
    from = repeat.from
  }
  return found.filter(([, at]) => at < frames)
}

describe('any change while the music plays', () => {
  it('leaves what the new song has there, and goes on as it', () => {
    const next = random(1224)
    const seen = { kept: 0, letGo: 0, struck: 0 }
    for (let round = 0; round < 60; round++) {
      const partOf = (): Partial<Wish> => {
        const startTick = next(END - 100)
        return next(2) === 0 ? {} : { repeat: { startTick, endTick: startTick + 60 + next(END - startTick - 60) } }
      }
      const before = written(next, 60)
      const after = written(next, next(20), before.filter(() => next(5) > 0))
      const volumes = Array.from({ length: next(5) }, () => [next(END), next(128)] as const).sort((a, b) => a[0] - b[0])
      const others = next(2) === 0 ? volumes : volumes.slice(1)
      const wish = partOf()
      const room = new Room()
      room.play(songIn(END, eventsOf(before, volumes), wish))
      begun(room)
      for (let turns = next(400); turns > 0 && room.core.playing; turns--) room.turn()
      if (!room.core.playing) continue
      const sounding = [...room.ear.held.values()].map(({ key }) => key)
      const speed = [100, 100, 80, 50][next(4)]!
      const song = songIn(END, eventsOf(after, others), { ...(next(2) === 0 ? wish : partOf()), speed })
      room.core.tell({ kind: 'change', song })
      while (room.core.playing && room.core.where()!.song !== song.id) room.turn()
      if (!room.core.playing) continue
      const frame = room.core.where()!.frame!
      const tick = frame / FRAMES_IN_TICK
      const down = after.filter(({ tick: from, length }) => from * FRAMES_IN_TICK < frame && tick <= Math.min(from + length, END))
        .map(({ key }) => key)
      const keys = [...room.ear.held.values()].map(({ key }) => key)
      // No key is held that the new song does not hold there. How hard it was struck may differ.
      expect(down).toEqual(expect.arrayContaining(keys))
      const volume = others.filter(([from]) => from * FRAMES_IN_TICK < frame).at(-1)?.[1] ?? 100
      expect(room.ear.lines.get(0) ?? '"7=100"').toContain(`"7=${volume}"`)
      seen.kept += keys.length
      seen.letGo += sounding.filter(key => !keys.includes(key)).length
      // From here on it strikes the keys of the new song at their frames.
      const since = room.ear.struck.length
      const from = room.ear.frame
      for (let turns = 0; turns < 200 && room.core.playing; turns++) room.turn()
      const expected = strikes(after, song, frame, room.ear.frame - from)
      const struck = room.struck(since).map(([key, at]) => [key, at - from] as const)
      // Two keys at one frame come in any order, and one at the last frame may come a frame later.
      expect(Math.abs(struck.length - expected.length)).toBeLessThanOrEqual(1)
      for (const [key, at] of struck) expect(expected.some(([other, there]) => other === key && Math.abs(there - at) <= 1)).toBe(true)
      seen.struck += struck.length
    }
    expect(seen.kept).toBeGreaterThan(50)
    expect(seen.letGo).toBeGreaterThan(50)
    expect(seen.struck).toBeGreaterThan(300)
  })
})
