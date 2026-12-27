// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { fillWritten, writtenCapacity } from '../../../../tools/alphatex/studio-web/gp-capacity.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { field, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const start = source => openGpArchive(String.raw`\track "Test" \instrument 25 ` + source, { engine, zip })
const reopen = editor => openGpArchive(editor.current.bytes, { engine, zip })
const check = (editor, bar, voice = 0) => writtenCapacity(editor.current.score, { ...at, bar, voice })
const line = (editor, bar, voice = 0) => editor.current.score.tracks[0].staves[0].bars[bar].voices[voice].beats
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
  .map(note => [note.track, note.pitch, note.start, note.duration])

it('counts a dotted chord once, a grace note as zero, and a single whole rest as 3/4', () => {
  const editor = start(String.raw`\ts 3 4 :8 0.1{gr} (0.1 0.2) r | :1 r | :4 0.1`)
  editor.edit(editBeat({ ...at, beat: 1 }, 'rhythm', { duration: 'Eighth', dots: 1 }))
  expect(check(editor, 0)).toMatchObject({ status: 'under', usedText: '5/4', capacity: 3,
    remainingText: '7/4', remaining: 1.75, fillable: true })
  expect(check(editor, 1)).toMatchObject({ status: 'full', remaining: 0, used: 3, fillable: false })
  editor.edit(fillWritten(at, 0, 1))
  const copy = reopen(editor)
  expect(check(copy, 0)).toMatchObject({ status: 'full', usedText: '3' })
  const music = line(copy, 0)
  expect(music[0].graceType).not.toBe(engine.model.GraceType.None)
  expect(music[1].notes).toHaveLength(2)
  expect(music[1].dots).toBe(1)
  expect(music.at(-1)).toMatchObject({ isRest: true, duration: engine.model.Duration.Quarter, dots: 2 })
  expect(line(copy, 1)).toHaveLength(1)
  expect(line(copy, 1)[0].isFullBarRest).toBe(true)
  expect(check(copy, 2).remaining).toBe(2)
})

it('finishes the active triplet and keeps a complete septuplet despite rounded playback ticks', () => {
  const editor = start(String.raw`\ts 1 4 :8 0.1{tu 3 2}*2 | \ts 2 4 :8 0.1{tu 7 4}*7`)
  expect(check(editor, 0)).toMatchObject({ usedText: '2/3', remainingText: '1/3' })
  expect(check(editor, 1)).toMatchObject({ status: 'full', used: 2, remainingText: '0' })
  editor.edit(fillWritten(at, 0, 1))
  const copy = reopen(editor)
  expect(line(copy, 0)).toHaveLength(3)
  expect(line(copy, 0)[2]).toMatchObject({
    isRest: true, duration: engine.model.Duration.Eighth, tupletNumerator: 3, tupletDenominator: 2,
  })
  expect(check(copy, 0).status).toBe('full')
  expect(line(copy, 1)).toHaveLength(7)
  expect(() => copy.edit(fillWritten(at, 0, 1))).toThrow()
  expect(copy.dirty).toBe(false)
})

it('fills a mixed 4/15-quarter gap with rests using only the two ratios already present', () => {
  const editor = start(String.raw`\ts 1 4 :8 0.1{tu 3 2} 0.1{tu 5 4}`)
  expect(check(editor, 0)).toMatchObject({ usedText: '11/15', remainingText: '4/15', fillable: true })
  editor.edit(fillWritten(at, 0, 0))
  const beats = line(reopen(editor), 0)
  expect(beats.slice(2).map(b => [b.isRest, b.duration, b.tupletNumerator, b.tupletDenominator]))
    .toEqual([[true, 32, 5, 4], [true, 16, 3, 2]])
  expect(beats.reduce((sum, beat) => sum + beat.playbackDuration, 0)).toBe(ticksPerQuarter)
})

it('writes only the chosen voice including its empty slot without moving another attack or measure', () => {
  const editor = start(String.raw`\ts 5 8 :4 0.1 | :4 0.1 \track "Other" :4 0.1 | :4 0.1`)
  editor.edit(editBeat(at, 'voice', { duration: 'Quarter' }))
  editor.edit(editMeasure(0, 'insert'))
  const before = heard(editor)
  expect(before).toHaveLength(4)
  expect(check(editor, 1, 1)).toMatchObject({ used: 0, remainingText: '5/2', fillable: true })
  editor.edit(fillWritten({ ...at, voice: 1 }, 0, 1))
  const copy = reopen(editor)
  expect(heard(copy)).toEqual(before)
  expect(check(copy, 0)).toMatchObject({ used: 1, status: 'under' })
  expect(check(copy, 0, 1)).toMatchObject({ used: 2.5, status: 'full' })
  expect(line(copy, 1, 1)).toHaveLength(1)
  expect(line(copy, 1, 1)[0]).toMatchObject({ isEmpty: false, isFullBarRest: true })
  expect(check(copy, 1, 0).used).toBe(0)
  expect(check(copy, 2, 1).used).toBe(0)
  expect(copy.current.score.masterBars).toHaveLength(3)
  for (const track of copy.current.score.tracks) expect(track.staves[0].bars).toHaveLength(3)
  editor.undo()
  expect(check(editor, 0, 1).used).toBe(1)
  expect(check(editor, 1, 1).used).toBe(0)
  editor.redo()
  expect(check(editor, 1, 1).status).toBe('full')
})

it('preserves an intentional pickup, free time and a simile while filling the last selected bar', () => {
  const editor = start(String.raw`\ac :4 0.1 | :4 0.1 | :4 r | :4 0.1`)
  editor.edit(setMeasure({ ...at, bar: 1 }, { free: true }))
  editor.edit((tree, score) => {
    const { measure } = gpPlace(tree, score, { ...at, bar: 2 }, 'bar')
    field(measure, 'SimileMark', 'Simple')
  })
  const pickup = editor.current.score.masterBars[0].calculateDuration()
  editor.edit(fillWritten(at, 0, 3))
  const copy = reopen(editor)
  expect([0, 1, 2, 3].map(i => check(copy, i).status)).toEqual(['pickup', 'free', 'simile', 'full'])
  expect(copy.current.score.masterBars[0].calculateDuration()).toBe(pickup)
  for (const bar of [0, 1, 2]) expect(line(copy, bar)).toHaveLength(1)
})

it('rejects overflow anywhere in the selection and preserves the original, undo and redo history', () => {
  const editor = start(String.raw`\ts 3 4 :4 0.1 | :1 0.1`)
  editor.edit(editBeat({ ...at, bar: 1 }, 'rhythm', { duration: 'Half' }))
  editor.undo()
  const before = editor.current
  expect(check(editor, 1)).toMatchObject({ status: 'over', remaining: -1, remainingText: '-1', fillable: false })
  expect(() => editor.edit(fillWritten(at, 0, 1))).toThrow(/2마디/)
  expect(editor.current).toBe(before)
  expect(editor.dirty).toBe(false)
  expect(editor.canUndo).toBe(false)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  editor.edit(fillWritten(at, 0, 1))
  expect([0, 1].map(i => check(editor, i).status)).toEqual(['full', 'full'])
  editor.undo()
  expect([0, 1].map(i => check(editor, i).used)).toEqual([1, 2])
})

it('rejects an invalid selection and inserting silence between tied attacks', () => {
  const editor = start(':4 0.1 | :4 0.1')
  editor.edit(tieForward(at))
  const before = editor.current
  expect(check(editor, 0)).toMatchObject({ status: 'under', fillable: false })
  expect(() => editor.edit(fillWritten(at, 0, 0))).toThrow(/붙임줄/)
  expect(check(editor, 0, 4).status).toBe('invalid')
  expect(() => editor.edit(fillWritten({ ...at, voice: 4 }, 0, 1))).toThrow()
  for (const [first, last] of [[-1, 1], [0, 2], [1, 0], [0, 0.5]])
    expect(() => editor.edit(fillWritten(at, first, last))).toThrow()
  expect(editor.current).toBe(before)
  expect(line(reopen(editor), 1)[0].notes[0].isTieDestination).toBe(true)
})

it('never rounds a gap shorter than a 256th into a writable rest', () => {
  const editor = start(':4 0.1')
  editor.edit(setMeasure(at, { numerator: 1, denominator: 64 }))
  editor.edit(editBeat(at, 'rhythm', { duration: '128th', dots: 2 }))
  const before = editor.current
  expect(check(editor, 0)).toMatchObject({ status: 'under', remainingText: '1/128', fillable: false })
  expect(() => editor.edit(fillWritten(at, 0, 0))).toThrow()
  expect(editor.current).toBe(before)
})
