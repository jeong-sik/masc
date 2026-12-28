// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as q } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import { setAutomation, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { gpPlace, one, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { composition, drumChannel } from '../../../../tools/alphatex/studio-web/harmony.mjs'
import { comparePassage } from '../../../../tools/alphatex/studio-web/song-comparison.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = source => open(String.raw`\track "Tab" \instrument 25 ` + source)
const read = archive => open(archive.current.bytes)
const music = archive => writtenMusic(archive.current)
const heard = archive => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
  .map(note => [note.start, note.pitch]).sort(([a, x], [b, y]) => a - b || x - y)

it('counts written bars once and compares a tie as a single attack, even across a repeat', async () => {
  const archive = guitar(':4 1.2 r r 0.1 | :4 0.1 r r r | :1 r')
  archive.edit(tieForward({ ...at, beat: 3 }))
  archive.edit(setMeasure(at, { start: true }))
  archive.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  archive.edit(setAutomation({ ...at, bar: 1 }, 'Tempo', 0, 93))
  const printed = music(archive)
  expect(archive.performance().bars.map(row => row.index)).toEqual([0, 1, 0, 1, 2])
  const held = printed.state({ ...at, bar: 1 })
  const span = printed.state({ ...at, anchor: 1 })
  expect(held.track).toBe(span.track)
  expect(held.tick).toBe(4 * q)
  expect(held.entry).toMatchObject({ pitch: 64, string: 1 })
  expect(held.picked).toEqual(new Set([span.track.notes[1].id]))
  expect(held.fretboard.positions().get(span.track.notes[1].id)).toEqual({ string: 1, fret: 0 })
  expect(span.range).toEqual({ firstBar: 1, lastBar: 2, startTick: 0, endTick: 8 * q })
  expect(span.nextBar).toEqual({ bar: 3, startTick: 8 * q, endTick: 12 * q })
  expect(span.song.tempos.at(-1)).toEqual({ tick: 4 * q, bpm: 93 })
  const reference = music(guitar(String.raw`\ts 5 4 :4 3.2 r r :2 2.1`)).state(at).song
  const result = await comparePassage(span, reference)
  expect(result).toMatchObject({ kind: 'match', transposition: 2, count: 2,
    hits: { intervals: 1, gaps: 1, lengths: 2 } })
  const after = printed.insert({ ...at, anchor: 1 }, { tick: span.nextBar.startTick, pitch: 55, string: 3 })
  archive.edit(after.change)
  const copy = read(archive)
  expect(noteAt(copy.current.score, after.move).realValue).toBe(55)
  expect(noteAt(copy.current.score, { ...at, bar: 1 }).isTieDestination).toBe(true)
  expect(heard(copy).at(-1)).toEqual([16 * q, 55])
})

it('hears other staves but ignores drums and reserves the tied string in the destination', () => {
  const archive = guitar(String.raw`:1 0.1 | :1 0.1
    \track "Bass" \instrument 25 :1 (1.2 0.3) | :1 r
    \track "Kit" \instrument percussion :1 38 | :1 38`)
  archive.edit(tieForward(at))
  const print = music(archive)
  const section = { startTick: 4 * q, endTick: 8 * q, tonic: 'C', scale: 'major', chord: 'C' }
  const state = print.state(at, [section])
  const result = composition(state)
  expect(result.current.chord.symbol).toBe('C')
  expect(result.current.source).toBe('held')
  expect(result.next.selected).toEqual(section)
  expect(result.next.classes).toEqual(new Set([4]))
  expect(result.ideas.length).toBeGreaterThan(0)
  expect(result.ideas.every(idea => idea.string !== 1 && idea.pitch !== 64)).toBe(true)
  const kit = { ...at, track: 2 }
  expect(print.state(kit)).toMatchObject({ writable: false, track: { channel: drumChannel } })
  expect(() => print.insert(kit, { tick: 0, pitch: 60 })).toThrow()
  expect(() => print.insert(at, { tick: 4 * q, pitch: 65, string: 1 })).toThrow()
  const candidate = { ...result.ideas[0], tick: result.destination }
  const edit = print.insert(at, candidate)
  archive.edit(edit.change)
  const copy = read(archive)
  expect(noteAt(copy.current.score, edit.move)).toMatchObject({ realValue: candidate.pitch, fret: candidate.fret })
  expect(noteAt(copy.current.score, { ...at, bar: 1 }).tieOrigin).toBe(noteAt(copy.current.score, at))
})

it('keeps a line free through the entire note, including later attacks of the other voice', () => {
  const archive = guitar(':4 0.2 r r r | :2 r r')
  const second = { ...at, bar: 1, voice: 1 }
  archive.edit(editBeat({ ...at, bar: 1 }, 'voice', { duration: 'Quarter' }))
  archive.edit(editBeat(second, 'insert', { duration: 'Quarter' }))
  archive.edit(editPitch({ ...second, beat: 1 }, 'add', { string: 1, fret: 0 }))
  const print = music(archive), before = archive.current
  const state = print.state(at, [{ startTick: 0, endTick: 4 * q, tonic: 'C', scale: 'major', chord: null }])
  expect(state.step).toBe(2 * q)
  const { ideas } = composition(state)
  expect(ideas.length).toBeGreaterThan(0)
  expect(ideas.every(idea => idea.string !== 1 && idea.pitch !== 64)).toBe(true)
  for (const input of [{ pitch: 65, string: 1 }, { pitch: 64, string: 2 }])
    expect(() => print.insert(at, { ...input, tick: 4 * q })).toThrow()
  expect(archive.current).toBe(before)
  const plan = print.insert(at, { pitch: 65, tick: 4 * q })
  archive.edit(plan.change)
  const copy = read(archive)
  expect(noteAt(copy.current.score, plan.move)).toMatchObject({ string: 5, fret: 6 })
  expect(heard(copy)).toEqual([[0, 59], [4 * q, 65], [5 * q, 64]])
  expect(() => archive.edit(plan.change)).toThrow()
  archive.undo()
  expect(heard(archive)).toEqual([[0, 59], [5 * q, 64]])
})

it('uses the pickup length and keeps the two tunings and strings of one part independent', () => {
  const archive = open(String.raw`\track "Pair" {instrument 25}
    \staff {score tabs} \tuning (E4 B3 G3 D3 A2 E2) \ac :4 0.6 | :4 0.6 r r r |
    \staff {score tabs} \tuning (E4 B3 G3 D3 A2 D2) :4 0.6 | :4 r r r r |`)
  const print = music(archive), other = { ...at, staff: 1 }
  expect(print.state(other).nextBar.startTick).toBe(q)
  expect(print.state(other).instrument.tuning.at(-1)).toBe(38)
  expect(print.state(at).instrument.tuning.at(-1)).toBe(40)
  const unison = print.insert(other, { pitch: 40, string: 6, tick: q })
  archive.edit(unison.change)
  const copy = read(archive)
  expect(noteAt(copy.current.score, { ...at, bar: 1 })).toMatchObject({ fret: 0, realValue: 40 })
  expect(noteAt(copy.current.score, unison.move)).toMatchObject({ fret: 2, realValue: 40 })
})

it('adds a chord tone at the selected beat without overwriting a capo-relative fret or spending redo on rejection', () => {
  const archive = guitar(':4 r 0.2 r r')
  archive.edit((tree, score) => {
    const staff = one(one(gpPlace(tree, score, at).part, 'Staves'), 'Staff')
    setProperty(staff, 'CapoFret', 'Fret', 2)
    setProperty(staff, 'FretCount', 'Fret', 5)
  })
  const pos = { ...at, beat: 1 }
  const printed = music(archive)
  const state = printed.state(pos)
  expect(state.instrument).toMatchObject({ capo: 2, frets: 5 })
  expect(state.entry).toMatchObject({ tick: q, pitch: 61, string: 2 })
  const plan = printed.insert(pos, { tick: q, pitch: 69, string: 1 })
  const temporary = read(archive)
  temporary.edit(plan.change)
  expect(heard(archive)).toEqual([[q, 61]])
  expect(heard(temporary)).toEqual([[q, 61], [q, 69]])
  archive.edit(plan.change)
  expect(noteAt(read(archive).current.score, plan.move)).toMatchObject({ fret: 3, string: 6 })
  archive.undo()
  const before = archive.current
  for (const input of [{ pitch: 62, string: 2 }, { pitch: 70 }, { pitch: 65 }, { pitch: 128 },
    { pitch: 69, string: 7 }, { pitch: 69, tick: 0 }, { pitch: 69, tick: 2 * q }])
    expect(() => music(archive).insert(pos, { tick: q, string: 1, ...input })).toThrow()
  expect(archive.current).toBe(before)
  expect(archive.canRedo).toBe(true)
  archive.redo()
  expect(heard(archive)).toEqual(heard(temporary))
})

it('checks the note where it was written while stepping past unequal lengths, a bar line and a grace', () => {
  const archive = guitar(':8 r :4 r r :8 r r r | :4 2.1{gr} 3.1 r r r')
  const before = archive.current.bytes.slice()
  const enter = (where, pitch) => {
    const score = music(archive)
    const step = score.insert(where, { pitch, tick: score.state(where).tick, string: 1 }, { advance: true })
    archive.edit(step.change)
    expect(noteAt(read(archive).current.score, where).realValue).toBe(pitch)
    return step.move
  }
  const second = enter(at, 65)
  expect(second).toMatchObject({ bar: 0, beat: 1, inputString: 1 })
  expect(music(archive).state(second).tick).toBe(q / 2)
  const third = enter(second, 66)
  expect(music(archive).state(third).tick).toBe(3 * q / 2)
  const next = enter({ ...at, beat: 5 }, 64)
  expect(next).toMatchObject({ bar: 1, anchor: 1, beat: 1 })
  expect(noteAt(archive.current.score, next).fret).toBe(3)
  for (let i = 0; i < 3; i++) archive.undo()
  expect(archive.current.bytes).toEqual(before)
})

it('makes the following rest in the same edit, including when starting in a newly appended measure', () => {
  const archive = guitar(':4 r')
  const original = archive.current.bytes.slice()
  for (const bar of [0, 1]) {
    const score = music(archive)
    const tick = bar ? score.state(at).nextTick : 0
    const step = score.insert(at, { pitch: 66, tick, string: 1 }, { advance: true })
    archive.edit(step.change)
    const copy = read(archive)
    expect(step.atEnd).toBe(false)
    expect(step.move).toMatchObject({ bar, beat: 1, note: 0 })
    const beats = copy.current.score.tracks[0].staves[0].bars[bar].voices[0].beats
    expect(beats.map(beat => [beat.displayStart, beat.displayDuration, beat.isRest]))
      .toEqual([[0, q, false], [q, q, true]])
    expect(beats[0].notes[0].fret).toBe(2)
    expect(copy.current.score.masterBars).toHaveLength(bar + 1)
    archive.undo()
    expect(archive.current.bytes).toEqual(original)
  }
})

it('stops on the last full beat and reserves the tail of an irregular rest for the next input', () => {
  const full = guitar(':1 r')
  const step = music(full).insert(at, { pitch: 65, tick: 0, string: 1 }, { advance: true })
  full.edit(step.change)
  expect(step.atEnd).toBe(true)
  expect(music(full).bars).toHaveLength(1)
  expect(noteAt(full.current.score, step.move).fret).toBe(1)
  const piano = open('\\track "Keys" \\staff{score} \\tuning piano \\instrument 0 \\ts 5 8 :1 r')
  const plan = music(piano).insert(at, { pitch: 48, tick: 0 }, { advance: true })
  piano.edit(plan.change)
  expect(plan.move.beat).toBe(1)
  expect(music(piano).state(plan.move).tick).toBe(2 * q)
  expect(heard(read(piano))).toEqual([[0, 48]])
})

it('adds a measure and note in one edit on the selected voice and keeps every staff aligned', () => {
  const archive = guitar(String.raw`\ts 1 8 :8 0.6 \track "Second" \instrument 25 :8 0.1`)
  archive.edit(editBeat(at, 'voice', { duration: 'Eighth' }))
  const pos = { ...at, voice: 1 }
  const print = music(archive)
  const state = print.state(pos)
  expect(state.nextBar).toBeNull()
  expect(state.step).toBe(q / 2)
  const plan = print.insert(pos, { pitch: 59, tick: state.range.endTick, string: 2 })
  archive.edit(plan.change)
  const copy = read(archive)
  expect(plan.move).toMatchObject({ bar: 1, voice: 1, beat: 0 })
  expect(noteAt(copy.current.score, plan.move)).toMatchObject({ string: 5, fret: 0 })
  expect(copy.current.score.tracks[1].staves[0].bars[1].isEmpty).toBe(true)
  expect(heard(copy)).toEqual([[0, 40], [0, 64], [q / 2, 59]])
  archive.undo()
  expect(music(archive).bars).toEqual(print.bars)
  expect(heard(archive)).toEqual([[0, 40], [0, 64]])
  archive.redo()
  expect(heard(archive)).toEqual(heard(copy))
})

it('keeps keyboard pitches off guitar strings, including a full rest in 5/8 and an empty GP voice', () => {
  const archive = open(String.raw`\track "Keys" \staff{score} \tuning piano \instrument 0
    \ts 5 8 :1 r | :4 c4 r :8 r`)
  const print = music(archive), state = print.state(at)
  const originalPitch = noteAt(archive.current.score, { ...at, bar: 1 }).realValue
  expect(state.fretboard.stringed).toBe(false)
  expect(state.instrument.chromatic).toBe(true)
  expect(state.entry.duration).toBe(2 * q)
  expect(() => print.insert(at, { pitch: 30, tick: 0, string: 1 })).toThrow()
  const piano = print.insert(at, { pitch: 30, tick: 0 })
  archive.edit(piano.change)
  const copy = read(archive)
  expect(heard(copy)).toEqual([[0, 30], [5 * q / 2, originalPitch]])
  expect(noteAt(copy.current.score, piano.move).beat.nextBeat.isRest).toBe(true)
  archive.edit(editMeasure(0, 'insert'))
  const next = music(archive).insert(at, { pitch: 90, tick: 5 * q / 2 })
  archive.edit(next.change)
  expect(heard(read(archive))).toEqual([[0, 30], [5 * q / 2, 90], [5 * q, originalPitch]])
})
