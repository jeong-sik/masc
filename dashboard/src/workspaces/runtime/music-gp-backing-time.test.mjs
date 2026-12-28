// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { alignmentOf } from '../../../../tools/alphatex/studio-web/backing-track-grid.mjs'
import { recordedMeasures } from '../../../../tools/alphatex/studio-web/gp-backing-time.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { copyWritten, deleteWritten, moveWritten, pasteWritten } from '../../../../tools/alphatex/studio-web/gp-range.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const editor = () => openGpArchive(String.raw`\track "Test" \instrument 25 :1 0.1 | 0.1 | 0.1 | 0.1`, { engine, zip })
const map = archive => recordedMeasures(archive.current.measureKeys, archive.performance().bars)
const marks = [{ bar: 1, seconds: -0.2 }, { bar: 3, seconds: 3 }]
const numbers = markers => markers.map(m => m.bar)

it('binds identical-looking bars by identity across moves, paste, deletion and history', () => {
  const archive = editor()
  const original = map(archive)(marks)
  const clip = copyWritten(archive.current, 2, 2)
  archive.edit(pasteWritten(clip, 2))
  const inserted = map(archive)(original)
  expect(numbers(inserted)).toEqual([1, 4])
  archive.edit(moveWritten(3, 3, 1))
  expect(numbers(map(archive)(inserted))).toEqual([1, 2])
  archive.edit(deleteWritten(1, 1))
  expect(() => map(archive)(original)).toThrow(/사라졌/)
  archive.undo()
  expect(numbers(map(archive)(original))).toEqual([1, 2])
  archive.undo()
  expect(numbers(map(archive)(inserted))).toEqual([1, 4])
  archive.undo()
  expect(numbers(map(archive)(inserted))).toEqual([1, 3])
  archive.redo()
  expect(numbers(map(archive)(original))).toEqual([1, 4])
  archive.edit(pasteWritten(clip, 0))
  expect(() => map(archive)(original)).toThrow(/첫 마디/)
})

it('retains separate beat anchors on a repeated visit through insertion, removal and undo', () => {
  const archive = editor()
  archive.edit(setMeasure(at, { start: true }))
  archive.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  const markers = map(archive)([marks[0], { bar: 4, position: 0.25, seconds: 1 }, { bar: 4, position: 0.75, seconds: 2 }])
  const clip = copyWritten(archive.current, 3, 3)
  archive.edit(pasteWritten(clip, 1))
  const moved = map(archive)(markers)
  expect(moved.slice(1)).toMatchObject([{ bar: 6, position: 0.25 }, { bar: 6, position: 0.75 }])
  archive.undo()
  expect(map(archive)(moved)).toEqual(markers)
  archive.undo()
  expect(() => map(archive)(markers)).toThrow(/사라졌/)
})

it('holds onto one visit of a repeated measure even if the same bar number still exists', () => {
  const archive = editor()
  archive.edit(setMeasure(at, { start: true }))
  archive.edit(setMeasure({ ...at, bar: 1 }, { times: 2 }))
  const bars = archive.performance().bars
  expect(bars.map(item => item.index)).toEqual([0, 1, 0, 1, 2, 3])
  const secondPass = map(archive)(marks)
  expect(alignmentOf({ timing: { bars }, maxTick: bars.at(-1).end }, secondPass, 5)).toEqual([
    { tick: 0, seconds: -0.2 }, { tick: bars[2].tick, seconds: 3 },
  ])
  archive.undo()
  expect(() => map(archive)(secondPass)).toThrow(/사라졌/)
  archive.redo()
  expect(numbers(map(archive)(secondPass))).toEqual([1, 3])
  const other = openGpArchive(archive.current.bytes, { engine, zip })
  expect(() => map(other)(secondPass)).toThrow()
})

it('lets a recording use the score clock without unmuting parts or changing solo export', () => {
  const archive = editor()
  const bars = archive.performance().bars.map(({ index, tick, end }) => [index, tick, end])
  archive.edit(setTrack(at, { state: 'Mute' }))
  expect(() => archive.performance({ listen: true })).toThrow(/음소거/)
  const clock = archive.performance({ listen: true, backing: true })
  expect(clock.bars.map(({ index, tick, end }) => [index, tick, end])).toEqual(bars)
  const notes = input => midiSourcePattern(importMidiSource(input)).notes.map(note => note.pitch)
  expect(notes(clock.bytes)).toEqual([])
  expect(notes(archive.performance({ part: 0 }).bytes)).toEqual([64, 64, 64, 64])
  expect(archive.current.score.tracks[0].playbackInfo.isMute).toBe(true)
})
