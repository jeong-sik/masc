// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { harmonyOf } from '../../../../tools/alphatex/studio-web/gp-harmony-edit.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { addTrack } from '../../../../tools/alphatex/studio-web/gp-track-add.mjs'
import { planScoreShift } from '../../../../tools/alphatex/studio-web/gp-transpose-score.mjs'

const deps = { engine, zip }
const guitar = (bars = ':1 0.1 | :1 0.1') => openGpArchive('\\track "Lead" \\instrument 25 ' + bars, deps)
const at = (track = 0, staff = 0, bar = 0) => ({ track, staff, bar, voice: 0, beat: 0, note: 0 })
const options = { scope: 'staff', range: 'selected', interval: { kind: 'semitones', value: 2 },
  keys: false, chords: false, harmony: false }
const plan = ({ current }, patch, pos = at()) => planScoreShift(current.tree, current.score, pos, { ...options, ...patch })
const notes = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
  .map(n => [n.track, n.start, n.pitch, n.duration, n.velocity]).sort(([a,,p], [b,,q]) => a - b || p - q)
const pitch = (editor, pos) => noteAt(editor.current.score, pos).realValue
const reopen = editor => openGpArchive(editor.current.bytes, deps)
const choice = { tonic: 'C', chord: 'C/E', scale: 'major', label: 'A' }
const bar = { first: 0, last: 0 }

function place(editor, pos, value) {
  editor.edit(editBeat(pos, 'insert', { duration: 'Quarter' }))
  editor.edit(editPitch(pos, 'add', value))
}

it('includes both piano clefs on request, skips silent bars and leaves kit messages unchanged', () => {
  const editor = guitar()
  editor.edit(addTrack({ kind: 'piano' }, deps))
  place(editor, at(1), { midi: 64 })
  place(editor, at(1, 1), { midi: 48 })
  editor.edit(addTrack({ kind: 'drums' }, deps))
  const articulation = editor.current.score.tracks[2].percussionArticulations.findIndex(a => a.outputMidiNumber === 38)
  place(editor, at(2), { articulation })
  const before = notes(editor)
  const move = plan(editor, { scope: 'track', range: 'all' }, at(1, 1))
  expect(move).toMatchObject({ first: 0, last: 1, staves: 2, pitches: 2, positions: 0 })
  editor.edit(move.change)
  const expected = track => before.map(([t, start, p, ...rest]) => [t, start, p + (track(t) ? 2 : 0), ...rest])
  expect(notes(reopen(editor))).toEqual(expected(t => t === 1))
  editor.undo()
  expect(notes(editor)).toEqual(before)
  editor.edit(plan(editor, { scope: 'score', range: 'all' }).change)
  expect(notes(reopen(editor))).toEqual(expected(t => t !== 2))
  editor.undo()
  expect(notes(reopen(editor))).toEqual(before)
  editor.redo()
  expect(notes(reopen(editor))).toEqual(expected(t => t !== 2))
})

it('keeps the compound extension, bass, altered tones and custom intervals in their own storage', () => {
  const editor = guitar()
  const choice = { tonic: 'C', chord: 'C7(b9,#11)/E', scale: '1 b2 3 #4 5 b7', label: 'B' }
  editor.edit(setChord(at(), { name: 'C6/9/E', strings: [0, 1, 0, 0, 0, 0], firstFret: 1 }))
  editor.setHarmony({ first: 0, last: 1 }, choice)
  const before = editor.current.bytes.slice()
  const move = plan(editor, { scope: 'score', harmony: true, chords: true })
  editor.edit(move.change)
  const stored = harmonyOf(editor.current.tree)
  const moved = { ...choice, tonic: 'D', chord: 'D7(b9,#11)/F#' }
  expect([...stored.values()]).toEqual([moved, choice])
  const current = openGpArchive(editor.current.bytes, { ...deps, harmony: stored })
  expect(harmonyOf(current.current.tree).get(0)).toEqual(moved)
  expect(harmonyOf(reopen(editor).current.tree).size).toBe(0)
  const chord = current.current.score.tracks[0].staves[0].bars[0].voices[0].beats[0].chord
  expect(chord).toMatchObject({ name: 'D6/9/F#', strings: [2, 3, 2, 2, 2, 2] })
  editor.undo()
  expect([...editor.current.bytes]).toEqual([...before])
  expect([...harmonyOf(editor.current.tree).values()]).toEqual([choice, choice])
})

it('moves a written key and an independent Studio choice once per bar without leaking the choice to GP', () => {
  const editor = guitar()
  editor.edit(setChord(at(), { name: 'C/E' }))
  editor.edit(setMeasure(at(), { key: -1, minor: false }))
  editor.setHarmony({ first: 0, last: 1 }, choice)
  const before = editor.current
  const move = plan(editor, { scope: 'score', keys: true, harmony: true, chords: true })
  expect(move).toMatchObject({ staves: 1, keys: 1, chords: 1, harmony: 1, pitches: 1 })
  expect(editor.current).toBe(before)
  editor.edit(move.change)
  const copy = reopen(editor)
  const bars = copy.current.score.tracks[0].staves[0].bars
  expect(bars[0].keySignature).toBe(1)
  expect(bars[1].keySignature).toBe(before.score.tracks[0].staves[0].bars[1].keySignature)
  expect(bars[0].voices[0].beats[0].chord.name).toBe('D/F#')
  expect([0, 1].map(b => pitch(copy, at(0, 0, b)))).toEqual([66, 64])
  expect(harmonyOf(copy.current.tree).size).toBe(0)
  const moved = { ...choice, tonic: 'D', chord: 'D/F#' }
  expect([...harmonyOf(editor.current.tree).values()]).toEqual([moved, choice])
  editor.undo()
  expect(notes(editor)).toEqual(notes(openGpArchive(before.bytes, deps)))
  expect([...harmonyOf(editor.current.tree).values()]).toEqual([choice, choice])
  editor.redo()
  expect(harmonyOf(editor.current.tree).get(0)).toEqual(moved)
})

it('resolves scale steps at each bar in a reverse selection and keeps its original keys', () => {
  const editor = guitar(':1 0.1 | :1 0.1 | :1 0.1')
  for (const [i, key] of [0, 1, 0].entries())
    editor.edit(setMeasure(at(0, 0, i), { key, minor: false }))
  const interval = { kind: 'degrees', direction: 1, number: 2 }
  editor.edit(plan(editor, { interval }, { ...at(), anchor: 1 }).change)
  const copy = reopen(editor)
  expect([0, 1, 2].map(i => pitch(copy, at(0, 0, i)))).toEqual([65, 66, 64])
  expect(copy.current.score.tracks[0].staves[0].bars.map(b => b.keySignature)).toEqual([0, 1, 0])
})

it('rejects an accidental in a later part and an out-of-range shift without consuming redo', () => {
  const editor = guitar(':1 0.1 \\track "Keys" \\staff {score} \\tuning piano \\instrument 0 :1 c4')
  editor.edit(setMeasure(at(), { key: 0, minor: false }))
  editor.edit(editPitch(at(1), 'add', { midi: 61 }))
  editor.edit(plan(editor, {}).change)
  editor.undo()
  const before = editor.current
  expect(() => plan(editor, { scope: 'score', interval: { kind: 'degrees', number: 2, direction: 1 } }))
    .toThrow(/2번 트랙 1번 보표.*조표 밖/)
  expect(() => plan(editor, { scope: 'score', interval: { kind: 'semitones', value: 80 } })).toThrow(/1번 트랙.*음역/)
  expect(editor.current).toBe(before)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(pitch(editor, at())).toBe(66)
})

it('rejects a pending harmony change even if the original GP bytes and score are still in use', () => {
  const editor = guitar()
  editor.setHarmony(bar, choice)
  const old = editor.current
  const pending = plan(editor, { scope: 'score', harmony: true })
  editor.setHarmony(bar, { ...choice, label: 'B' })
  const current = editor.current
  expect(current.score).toBe(old.score)
  expect(() => editor.edit(pending.change)).toThrow(/작곡 설정이 바뀌/)
  expect(editor.current).toBe(current)
  expect(harmonyOf(editor.current.tree).get(0).label).toBe('B')
  expect(pitch(editor, at())).toBe(64)
})

it('refuses invalid ranges, a non-moving interval, and a part-only change to shared settings', () => {
  const editor = guitar()
  for (const patch of [{ scope: 'part' }, { range: '' }, { chords: undefined }, { keys: true }, { harmony: true },
    { interval: { kind: 'semitones', value: 0.5 } }, { interval: { kind: 'interval', number: 1, direction: 1, quality: 'perfect' } },
    { chords: true, interval: { kind: 'degrees', number: 3, direction: 1 } }])
    expect(() => plan(editor, patch)).toThrow()
  expect(() => plan(editor, {}, { ...at(), anchor: 2 })).toThrow(/선택 시작/)
  expect(editor.canUndo).toBe(false)
})
