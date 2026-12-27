// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as q } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenCapacity } from '../../../../tools/alphatex/studio-web/gp-capacity.mjs'
import { putInstrumentChord } from '../../../../tools/alphatex/studio-web/gp-instrument-edit.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { gpPlace, one, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open('\\track "Strings" \\instrument 25 ' + body)
const saved = editor => open(editor.current.bytes)
const key = (pitch, string, velocity = 96) => ({ pitch, string, velocity })
const beats = (editor, bar = 0, voice = 0) => editor.current.score.tracks[0].staves[0].bars[bar].voices[voice].beats
const shape = beat => beat.notes.map(n => [n.realValue, n.string, n.fret])
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
  .sort((a, b) => a.start - b.start || a.pitch - b.pitch)
const attacks = editor => heard(editor).map(n => [n.start, n.pitch])

function write(editor, pos, notes) {
  const edit = putInstrumentChord(editor.current, pos, notes)
  editor.edit(edit.change)
  return edit
}

function neck(editor, capo, frets) {
  editor.edit((tree, score) => {
    const staff = one(one(gpPlace(tree, score, at).part, 'Staves'), 'Staff')
    setProperty(staff, 'CapoFret', 'Fret', capo)
    setProperty(staff, 'FretCount', 'Fret', frets)
  })
}

it('reassigns the first key to fit the whole shape, keeping a shared beat and the written dynamics intact', () => {
  const editor = guitar(':4 0.3 r r')
  neck(editor, 0, 5)
  editor.edit(setMark(at, 'Dynamic', 'P'))
  editor.edit(editBeat(at, 'duplicate'))
  const before = heard(editor)
  // 64 fits either string, but only string 1 reaches 66 on this neck.
  const plan = write(editor, at, [key(64, undefined, 1), key(66, undefined, 127)])
  expect(plan.atEnd).toBe(false)
  expect(plan.move).toMatchObject({ ...at, beat: 1 })
  const copy = saved(editor)
  expect(shape(beats(copy)[0])).toEqual([[55, 4, 0], [64, 5, 5], [66, 6, 2]])
  expect(shape(beats(copy)[1])).toEqual([[55, 4, 0]])
  expect(beats(copy)[0].dynamics).toBe(engine.model.DynamicValue.P)
  const after = heard(copy)
  expect(after.map(n => [n.start, n.pitch])).toEqual([[0, 55], [0, 64], [0, 66], [q, 55]])
  expect(after.slice(0, 3).every(n => n.velocity === before[0].velocity)).toBe(true)
  editor.undo()
  expect(heard(editor)).toEqual(before)
  editor.redo()
  expect(heard(editor)).toEqual(after)
})

it('honors fixed strings received last and rejects a bad chord without losing redo', () => {
  const editor = guitar(':4 r r r r')
  neck(editor, 2, 10)
  write(editor, at, [key(66), key(67, 1)])
  expect(shape(beats(saved(editor))[0])).toEqual([[66, 5, 5], [67, 6, 1]])
  editor.undo()
  const before = editor.current
  for (const notes of [
    [], [key(66), key(66, 2)], [key(66, 1), key(67, 1)], [key(66), key(75, 1)],
    [key(66), key(65, 1)], [key(66), key(120)], [key(66), key(67, 7)],
    [key(66), key(67, 0)], [key(66), key(67, 1, 0)], [key(66), key(128)],
  ]) expect(() => write(editor, at, notes)).toThrow()
  expect(editor.current).toBe(before)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(attacks(saved(editor))).toEqual([[0, 66], [0, 67]])
})

it('reserves a tie from the previous bar and another voice entering halfway through the new chord', () => {
  const editor = guitar(':1 0.1 | :4 0.1 0.2 r r')
  editor.edit(tieForward(at))
  const pos = { ...at, bar: 1, voice: 1 }
  editor.edit(editBeat({ ...at, bar: 1 }, 'voice', { duration: 'Half' }))
  const before = editor.current
  for (const conflict of [key(65, 1), key(64, 3), key(61, 2), key(59, 3)]) {
    expect(() => write(editor, pos, [key(51, 4), conflict])).toThrow()
    expect(editor.current).toBe(before)
  }
  const plan = write(editor, pos, [key(65), key(51, 4)])
  expect(plan.move).toMatchObject({ ...pos, beat: 1 })
  const copy = saved(editor)
  const [first, rest] = beats(copy, 1, 1)
  expect(shape(first)).toEqual([[65, 4, 10], [51, 3, 1]])
  expect(rest).toMatchObject({ isRest: true, duration: engine.model.Duration.Half })
  expect(beats(copy, 1)[0].notes[0].tieOrigin).toBe(beats(copy)[0].notes[0])
  expect(attacks(copy)).toEqual([[0, 64], [4 * q, 51], [4 * q, 65], [5 * q, 59]])
  editor.undo()
  expect(beats(editor, 1, 1)).toHaveLength(1)
  expect(beats(editor, 1, 1)[0].isRest).toBe(true)
})

it('keeps a ringing string free through the next attack and releases it at the written rest', () => {
  const editor = guitar(':4 0.1 0.2 r r')
  editor.edit(setMark(at, 'LetRing', true))
  const pos = { ...at, beat: 1 }
  expect(() => write(editor, pos, [key(65, 1)])).toThrow()
  expect(() => write(editor, pos, [key(64, 3)])).toThrow()
  const next = write(editor, pos, [key(65)])
  expect(shape(beats(editor)[1])).toEqual([[59, 5, 0], [65, 4, 10]])
  write(editor, next.move, [key(67, 1)])
  const copy = saved(editor)
  expect(shape(beats(copy)[2])).toEqual([[67, 6, 3]])
  expect(beats(copy)[0].notes[0].isLetRing).toBe(true)
})

it.each([['SlideOut', '1', 'slideTarget'], ['HopoOrigin', true, 'hammerPullDestination']])(
  'keeps both ends of %s connected across a new attack', (mark, value, link) => {
    const editor = guitar(':4 0.1 r 2.1 r')
    editor.edit(setMark(at, mark, value))
    const pos = { ...at, beat: 1 }
    expect(() => write(editor, pos, [key(65, 1)])).toThrow()
    write(editor, pos, [key(65)])
    const [start, middle, end] = beats(saved(editor))
    expect(shape(middle)).toEqual([[65, 5, 6]])
    expect(start.notes[0][link]).toBe(end.notes[0])
  })

it('plays concert pitches on a transposing keyboard and advances through a split whole rest before the barline', () => {
  const editor = open('\\track "Keys" \\staff{score} \\tuning piano \\instrument 0 \\displaytranspose 12 ' +
    '\\ts 5 8 :1 r | :4 r r :8 r')
  expect(() => write(editor, at, [key(54), key(66, 1)])).toThrow()
  const first = write(editor, at, [key(54), key(66)])
  expect(first.move).toEqual({ ...at, beat: 1 })
  const line = beats(saved(editor))
  expect(line.map(b => [b.duration, b.isRest])).toEqual([[2, false], [8, true]])
  const transpose = line[0].voice.bar.staff.displayTranspositionPitch
  expect(Math.abs(transpose)).toBe(12)
  expect(line[0].notes.map(n => [n.isPiano, n.displayValueWithoutBend])).toEqual([
    [true, 54 - transpose], [true, 66 - transpose],
  ])
  const next = write(editor, first.move, [key(60)])
  expect(next.move).toEqual({ ...at, bar: 1 })
  expect(attacks(saved(editor))).toEqual([[0, 54], [0, 66], [2 * q, 60]])
})

it('maps MIDI keys to the kit articulations and fails the whole input if a pad is missing', () => {
  const editor = open('\\track "Kit" \\instrument percussion :4 r 38 36 42')
  const before = editor.current
  expect(() => write(editor, at, [key(36), key(127)])).toThrow()
  expect(() => write(editor, at, [key(36, 1)])).toThrow()
  expect(() => write(editor, { ...at, beat: 1 }, [key(36), key(38)])).toThrow()
  expect(editor.current).toBe(before)
  write(editor, at, [key(36), key(38)])
  const copy = saved(editor)
  const kit = copy.current.score.tracks[0].percussionArticulations
  expect(beats(copy)[0].notes.map(n => kit[n.percussionArticulation].outputMidiNumber)).toEqual([36, 38])
  expect(heard(copy).filter(n => n.start === 0).map(n => [n.channel, n.pitch])).toEqual([[9, 36], [9, 38]])
})

it('adds one fitting rest, then stops on the last available beat without appending a measure', () => {
  const editor = guitar(':2 r')
  editor.edit(editBeat(at, 'rhythm', { duration: 'Half', dots: 1 }))
  const first = write(editor, at, [key(64), key(59)])
  expect(first.move).toMatchObject({ ...at, beat: 1 })
  expect(beats(editor)[1]).toMatchObject({ isRest: true, duration: engine.model.Duration.Quarter, dots: 0 })
  expect(writtenCapacity(editor.current.score, at).status).toBe('full')
  const last = write(editor, first.move, [key(55)])
  expect(last.atEnd).toBe(true)
  expect(last.move).toMatchObject({ ...at, beat: 1 })
  const copy = saved(editor)
  expect(copy.current.score.masterBars).toHaveLength(1)
  expect(attacks(copy)).toEqual([[0, 59], [0, 64], [3 * q, 55]])
  editor.undo()
  expect(beats(editor)[1].isRest).toBe(true)
  editor.undo()
  expect(beats(editor)).toHaveLength(1)
  expect(beats(editor)[0].isRest).toBe(true)
})

it('counts a new voice only once in 1/8 and continues an incomplete triplet on its own grid', () => {
  const editor = guitar('\\ts 1 8 :8 0.2')
  const second = { ...at, voice: 1 }
  const plan = write(editor, second, [key(64)])
  expect(plan.atEnd).toBe(true)
  expect(beats(saved(editor), 0, 1).map(b => b.duration)).toEqual([8])
  expect(writtenCapacity(editor.current.score, second).status).toBe('full')
  editor.undo()
  expect(beats(editor)[0].voice.bar.voices[1]?.isEmpty ?? true).toBe(true)
  const triple = guitar('\\ts 1 4 :8 0.3{tu 3 2}*2')
  const next = write(triple, { ...at, beat: 1 }, [key(64)])
  expect(next.move).toMatchObject({ ...at, beat: 2 })
  const copy = saved(triple)
  expect(beats(copy)[2]).toMatchObject({ isRest: true, tupletNumerator: 3, tupletDenominator: 2 })
  expect(writtenCapacity(copy.current.score, at).status).toBe('full')
})

it('fits the first chord of a missing voice inside a pickup without delaying the downbeat', () => {
  const editor = guitar('\\ac :8 0.2 | :4 0.3 r r r')
  const plan = write(editor, { ...at, voice: 1 }, [key(64), key(50)])
  expect(plan.move).toMatchObject({ ...at, voice: 1, bar: 1 })
  const copy = saved(editor)
  expect(beats(copy, 0, 1).map(b => b.duration)).toEqual([8])
  expect(attacks(copy)).toEqual([[0, 50], [0, 59], [0, 64], [q / 2, 55]])
})

it('creates a voice, its chord and its shortened next rest together in 3/8', () => {
  const editor = guitar('\\ts 3 8 :8 0.5 r r')
  const pos = { ...at, voice: 1 }
  const plan = write(editor, pos, [key(64), key(59)])
  expect(plan.move).toMatchObject({ ...pos, beat: 1 })
  const copy = saved(editor)
  expect(beats(copy, 0, 1).map(b => [b.duration, b.isRest])).toEqual([[4, false], [8, true]])
  expect(writtenCapacity(copy.current.score, pos).status).toBe('full')
  expect(attacks(copy)).toEqual([[0, 45], [0, 59], [0, 64]])
  editor.undo()
  expect(editor.canUndo).toBe(false)
  expect(attacks(editor)).toEqual([[0, 45]])
})

it('refuses a changed document, nonexistent beat, grace or wrong string after round trip without spending undo', () => {
  const editor = guitar(':4 r')
  const plan = putInstrumentChord(editor.current, at, [key(55, 3), key(64, 1)])
  const before = editor.current
  for (const pos of [{ ...at, bar: 1 }, { ...at, beat: 1 }, { ...at, voice: 4 }])
    expect(() => write(editor, pos, [key(64)])).toThrow()
  expect(() => editor.edit((tree, score) => {
    const verify = plan.change(tree, score)
    const { head } = gpPlace(tree, score, { ...at, note: 1 }, 'note')
    // The second string at fret 5 has the same pitch as the first open.
    setProperty(head, 'String', 'String', 4)
    setProperty(head, 'Fret', 'Fret', 5)
    return verify
  })).toThrow(/줄이나 프렛/)
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
  editor.edit(setMark(at, 'Dynamic', 'P'))
  const changed = editor.current
  expect(() => editor.edit(plan.change)).toThrow()
  expect(editor.current).toBe(changed)
  const grace = guitar(':4 0.1{gr} 0.2 r r r')
  expect(() => write(grace, at, [key(55)])).toThrow()
  expect(grace.dirty).toBe(false)
})
