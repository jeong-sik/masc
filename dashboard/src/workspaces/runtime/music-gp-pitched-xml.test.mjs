// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { inputPath, readStudioScore, studioGp } from '../../../../tools/alphatex/studio-web/gp-staff-input.mjs'
import { gpPlace, property } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { moveTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const open = source => openGpArchive(source, { engine, zip })
const raw = bytes => engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const source = '\\track "Keys" \\staff {score} \\tuning piano \\instrument 0 :4 c4 c4 r r ' +
  '\\track "Fretted" \\staff {score} \\instrument 25 :4 0.1 r r r'
const staff = (score, track = 0) => score.tracks[track].staves[0]

it('keeps required GP positions on disk but edits a MIDI pitch after reopening and reordering', () => {
  const a = open(source)
  const first = a.current
  const file = raw(first.bytes)
  const screen = readStudioScore(engine, zip, first.bytes, new engine.Settings())
  expect(staff(screen).isStringed).toBe(false)
  expect(staff(screen, 1).isStringed).toBe(true)
  expect(noteAt(screen, at).realValue).toBe(noteAt(file, at).realValue)
  expect(staff(file).showTablature).toBe(false)
  expect(noteAt(file, at)).toMatchObject({ realValue: 60, isStringed: true })
  expect(noteAt(first.score, at)).toMatchObject({ realValue: 60, isPiano: true })
  expect(property(gpPlace(first.tree, first.score, at).head, 'String')).toBeUndefined()
  a.edit(editPitch(at, 'move', { midi: 34 }))
  a.edit(editPitch({ ...at, beat: 1 }, 'move', { midi: 34 }))
  a.edit(tieForward(at))
  a.edit(copyTrack(at, { name: 'Copy', empty: false }))
  a.edit(moveTrack(at, 1))
  const b = open(a.current.bytes)
  const loaded = b.current.score
  expect(loaded.tracks.map(t => t.staves[0].isStringed)).toEqual([true, false, false])
  expect(noteAt(loaded, at)).toMatchObject({ string: 6, fret: 0, realValue: 64 })
  for (const track of [1, 2]) {
    const pos = { ...at, track }
    const note = noteAt(loaded, pos)
    expect(note).toMatchObject({ realValue: 34, isPiano: true })
    expect(note.tieDestination).toBe(noteAt(loaded, { ...pos, beat: 1 }))
    expect(noteAt(raw(b.current.bytes), pos)).toMatchObject({ realValue: 34, isStringed: true })
  }
  const heard = midiSourcePattern(importMidiSource(b.performance().bytes)).notes
  expect(heard.filter(note => note.pitch === 34).map(note => note.duration)).toEqual([1920, 1920])
  const bytes = a.current.bytes.slice()
  a.undo()
  expect(staff(a.current.score).isStringed).toBe(false)
  a.redo()
  expect(Array.from(a.current.bytes)).toEqual(Array.from(bytes))
  expect(noteAt(first.score, at).realValue).toBe(60)
})

it('keeps a hidden TAB on a guitar with a piano sound and requires explicit staff addresses', () => {
  const score = open(source).current.score
  score.tracks[1].playbackInfo.program = 0
  const bytes = studioGp(engine, zip, score)
  const restored = open(bytes).current.score
  expect(staff(restored)).toMatchObject({ isStringed: false, showTablature: false })
  expect(staff(restored, 1)).toMatchObject({ isStringed: true, showTablature: false })
  const files = zip.unzipSync(bytes)
  delete files[inputPath]
  const external = zip.zipSync(files)
  const thirdParty = open(external).current
  expect(staff(thirdParty.score).isStringed).toBe(true)
  expect(thirdParty.bytes).toBe(external)
  for (const invalid of [[], [[3, 0]], [[0, -1]], [[0, 0], [0, 0]], [[0, 0, 0]]]) {
    const tagged = zip.zipSync({ ...files, [inputPath]: [zip.strToU8(JSON.stringify(invalid)), { level: 0 }] })
    expect(() => open(tagged)).toThrow(/보표/)
  }
})
