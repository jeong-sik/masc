// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { chordFingers, linkChord, setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { planChordShift, shiftedChord } from '../../../../tools/alphatex/studio-web/gp-transpose-chords.mjs'
import { planScoreShift } from '../../../../tools/alphatex/studio-web/gp-transpose-score.mjs'
import { append, attr, children, field, gpPlace, one, property, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const deps = { engine, zip }
const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const guitar = notes => openGpArchive('\\track "Guitar" \\instrument 25 ' + notes, deps)
const reopen = editor => openGpArchive(editor.current.bytes, deps)
const staff = (editor, pos = at) => editor.current.score.tracks[pos.track].staves[pos.staff]
const beat = (editor, pos = at) => staff(editor, pos).bars[pos.bar].voices[pos.voice].beats[pos.beat]
const notes = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes.map(n => n.pitch)
const f = { name: 'F', strings: [1, 1, 2, 3, 3, 1], firstFret: 1,
  fingers: ['Index', 'Index', 'Middle', 'Pinky', 'Ring', 'Index'], showName: false, showFingering: false }
const xmlStaff = (tree, pos = at) => children(one(tree.row('Tracks', tree.order[pos.track]), 'Staves'), 'Staff')[pos.staff]
const items = (tree, pos, key = 'DiagramCollection') => children(one(property(xmlStaff(tree, pos), key), 'Items'), 'Item')
const shift = (editor, step, pos = at) => planChordShift(editor.current.tree, editor.current.score, staff(editor, pos),
  { first: pos.bar, last: pos.bar }, step)
const withNotes = (editor, step, pos, scope) => planScoreShift(editor.current.tree, editor.current.score, pos,
  { interval: { kind: 'semitones', value: step }, range: 'selected', scope, chords: true, keys: false, harmony: false })

it('keeps chord quality, spells a slash chord member in the new key and transposes unrelated bass notes', () => {
  expect(shiftedChord('Cmaj7/B', 6)).toBe('F#maj7/E#')
  expect(shiftedChord('C7/Bb', -2)).toBe('Bb7/Ab')
  expect(shiftedChord('Dbm7b5/F', 2)).toBe('Ebm7b5/G')
  expect(shiftedChord('C5/F', 2)).toBe('D5/G')
  expect(shiftedChord('C#maj7/B#', -12)).toBe('C#maj7/B#')
  expect(shiftedChord('C6/9/E', 2)).toBe('D6/9/F#')
  expect(shiftedChord('C7(b9,#11)/E', 2)).toBe('D7(b9,#11)/F#')
  for (const bad of ['Custom', 'C7/', 'C/B/G', 'C6/9/9', 'Cm7(#9)', 'C7(#5,b13)', 'C7(9,b9)', '', null])
    expect(() => shiftedChord(bad, 2)).toThrow()
  expect(() => shiftedChord('F', 0.5)).toThrow()
})

it('moves one shared diagram on notes and rests in two voices with a pitch edit, keeping adjacent bars intact', () => {
  const input = guitar(':2 0.1 r')
  input.edit(setChord(at, f))
  const old = beat(input).chordId
  input.edit(linkChord({ ...at, beat: 1 }, old))
  input.edit(editBeat(at, 'voice', { duration: 'Whole' }))
  input.edit(linkChord({ ...at, voice: 1 }, old))
  input.edit(editMeasure(0, 'duplicate'))
  input.edit(editMeasure(1, 'duplicate'))
  const editor = reopen(input)
  const middle = { ...at, bar: 1 }
  const plan = withNotes(editor, 2, middle, 'staff')
  expect(plan).toMatchObject({ pitches: 1, chords: 3 })
  const before = editor.current.bytes.slice()
  editor.edit(plan.change)
  const copy = reopen(editor)
  const changed = beat(copy, middle)
  expect(changed.chordId).not.toBe(old)
  expect(changed.chord).toMatchObject({ name: 'G', strings: [3, 3, 4, 5, 5, 3],
    showDiagram: true, showName: false, showFingering: false })
  expect(new Set(changed.chord.barreFrets)).toEqual(new Set([3]))
  expect(chordFingers(gpPlace(copy.current.tree, copy.current.score, middle), middle, changed)).toEqual(f.fingers)
  for (const rest of [{ ...middle, beat: 1 }, { ...middle, voice: 1 }]) {
    expect(beat(copy, rest).isRest).toBe(true)
    expect(beat(copy, rest).chord).toBe(changed.chord)
  }
  for (const bar of [0, 2]) {
    expect(beat(copy, { ...at, bar }).chordId).toBe(old)
    expect(beat(copy, { ...at, bar, voice: 1 }).chord.strings).toEqual(f.strings)
  }
  expect(notes(copy)).toEqual([64, 66, 64])
  editor.undo()
  expect(editor.current.bytes).toEqual(before)
  editor.redo()
  expect(beat(reopen(editor), middle).chordId).toBe(changed.chordId)
})

it('keeps manually chosen fingers when a free index finger can barre the former open strings', () => {
  const editor = guitar(':1 r')
  editor.edit(setChord(at, { name: 'Em', strings: [0, 0, 0, 2, 2, 0],
    fingers: ['', '', '', 'Ring', 'Middle', ''] }))
  editor.edit(shift(editor, 1).change)
  const copy = reopen(editor)
  expect(beat(copy).chord).toMatchObject({ name: 'Fm', strings: [1, 1, 1, 3, 3, 1] })
  expect(chordFingers(gpPlace(copy.current.tree, copy.current.score, at), at, beat(copy)))
    .toEqual(['Index', 'Index', 'Index', 'Ring', 'Middle', 'Index'])
})

it('refingers an open voicing under a capo without adding an omitted seventh or losing its bass', () => {
  const editor = guitar(':1 r')
  editor.edit(tree => { setProperty(xmlStaff(tree), 'CapoFret', 'Fret', 2) })
  editor.edit(setChord(at, { name: 'Dmaj7/F#', strings: [0, 1, 0, 2, 3, 0], showDiagram: false }))
  const old = beat(editor).chordId
  editor.edit(shift(editor, -2).change)
  const copy = reopen(editor)
  const { chord } = beat(copy)
  expect(chord).toMatchObject({ name: 'Cmaj7/E', showName: true, showDiagram: false, showFingering: true })
  const played = chord.strings.flatMap((fret, i) => fret < 0 ? [] : [staff(copy).tuning[i] + staff(copy).capo + fret])
  expect(new Set(played.map(pitch => pitch % 12))).toEqual(new Set([0, 4, 7]))
  expect(Math.min(...played) % 12).toBe(4)
  expect(staff(copy).hasChord(old)).toBe(false)
  expect(items(copy.current.tree, at, 'DiagramWorkingSet').map(item => attr(item, 'id'))).toEqual([beat(copy).chordId])
  editor.edit(setChord(at, null))
  expect(items(editor.current.tree, at)).toEqual([])
})

it('transposes piano chord names on rests without manufacturing a fret diagram for either staff', () => {
  const editor = guitar(':1 0.1')
  editor.edit(addTrack({ kind: 'piano' }, deps))
  const upper = { ...at, track: 1 }, lower = { ...upper, staff: 1 }
  expect(shift(editor, 2, upper).count).toBe(0)
  editor.edit(editBeat(lower, 'insert', { duration: 'Whole' }))
  editor.edit(setChord(lower, { name: 'Am7/G' }))
  expect(shift(editor, 12, lower).count).toBe(0)
  editor.edit(withNotes(editor, 2, upper, 'track').change)
  const copy = reopen(editor)
  expect(beat(copy, lower).chord).toMatchObject({ name: 'Bm7/A', strings: [], showDiagram: false, showFingering: false })
  expect(one(items(copy.current.tree, lower)[0], 'Diagram')).toBeUndefined()
  expect(items(copy.current.tree, upper)).toEqual([])
  expect(notes(copy)).toEqual([64])
})

it('isolates matching IDs on two staves, preserving their imported items even after the last reference moves', () => {
  const input = guitar(':1 0.1')
  input.edit(setChord(at, f))
  const old = beat(input).chordId
  input.edit(copyTrack(at, { name: 'Other', empty: false }))
  const other = { ...at, track: 1 }
  input.edit(tree => {
    append(one(items(tree, other)[0], 'Diagram'), 'PrivateProperty', 'keep')
  })
  const editor = reopen(input)
  expect(beat(editor, other).chordId).toBe(old)
  editor.edit(shift(editor, 2).change)
  expect(beat(editor, other).chordId).toBe(old)
  expect(beat(editor).chord.name).toBe('G')
  editor.undo()
  editor.edit(withNotes(editor, 2, at, 'score').change)
  const copy = reopen(editor)
  expect(beat(copy).chordId).not.toBe(beat(copy, other).chordId)
  for (const pos of [at, other]) {
    expect(beat(copy, pos).chord.name).toBe('G')
    expect(staff(copy, pos).getChord(old).name).toBe('F')
  }
  const imported = items(copy.current.tree, other).find(item => attr(item, 'id') === old)
  expect(one(one(imported, 'Diagram'), 'PrivateProperty').textContent).toBe('keep')
  expect(notes(copy)).toEqual([66, 66])
})

it('rejects impossible fret ranges, unknown names and unrecognized fingers before consuming undo or redo', () => {
  const editor = guitar(':1 r')
  editor.edit(tree => { setProperty(xmlStaff(tree), 'FretCount', 'Fret', 1) })
  editor.edit(setChord(at, { name: 'E5', strings: [0, 0, -1, -1, -1, 0] }))
  editor.edit(setChord(at, { name: 'Unknown' }))
  editor.undo()
  const before = editor.current
  expect(() => shift(editor, 2)).toThrow(/1마디.*프렛 범위/)
  expect(editor.current).toBe(before)
  editor.redo()
  expect(() => shift(editor, 2)).toThrow(/코드 기호/)
  const bad = guitar(':1 0.1')
  bad.edit(setChord(at, f))
  bad.edit(tree => {
    const diagram = one(items(tree, at)[0], 'Diagram')
    one(one(diagram, 'Fingering'), 'Position').setAttribute('finger', 'custom')
  })
  expect(() => shift(bad, 2)).toThrow(/손가락/)
  bad.undo()
  bad.edit(tree => { setProperty(xmlStaff(tree), 'PartialCapoFret', 'Fret', 1) })
  expect(() => shift(bad, 2)).toThrow(/부분 카포/)
  bad.undo()
  expect(() => shift(bad, 127)).toThrow(/MIDI/)
  bad.edit(tree => {
    const item = items(tree, at)[0]
    item.parentElement.append(item.cloneNode(true))
  })
  expect(() => shift(bad, 2)).toThrow(/구별/)
})

it('rejects stale plans, broken links and a changed display flag in the reopened GP', () => {
  const editor = guitar(':2 0.1 r')
  editor.edit(setChord(at, f))
  const stale = shift(editor, 2)
  editor.edit(setChord({ ...at, beat: 1 }, { name: 'A/C#' }))
  const before = editor.current
  expect(() => editor.edit(stale.change)).toThrow(/악보가 바뀌었/)
  const plan = shift(editor, 2)
  expect(plan.count).toBe(2)
  for (const corrupt of [
    (tree, score) => field(gpPlace(tree, score, at).pulse, 'Chord', null),
    tree => setProperty(xmlStaff(tree), 'CapoFret', 'Fret', 1),
    (tree, score) => {
      const id = one(gpPlace(tree, score, at).pulse, 'Chord').textContent
      const item = items(tree, at).find(node => attr(node, 'id') === id)
      const flag = children(one(item, 'Diagram'), 'Property').find(node => attr(node, 'name') === 'ShowFingering')
      flag.setAttribute('value', 'true')
    },
  ]) {
    expect(() => editor.edit((...args) => {
      const check = plan.change(...args)
      corrupt(args[0], args[1])
      return check
    })).toThrow(/코드/)
    expect(editor.current).toBe(before)
  }
  editor.edit(plan.change)
  expect(beat(reopen(editor), { ...at, beat: 1 }).chord.name).toBe('B/D#')
})
