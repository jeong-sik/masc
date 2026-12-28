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

function keyboardChord(pitches, fresh) {
  const { model } = engine, score = new model.Score()
  const track = new model.Track(), stave = new model.Staff()
  const bar = new model.Bar(), voice = new model.Voice()
  track.playbackInfo.program = 0
  stave.showStandardNotation = true
  stave.showTablature = false
  score.addMasterBar(new model.MasterBar())
  score.addTrack(track)
  track.addStaff(stave)
  stave.addBar(bar)
  bar.addVoice(voice)
  for (const index of [0, 1]) {
    const beat = new model.Beat()
    beat.duration = model.Duration.Half
    voice.addBeat(beat)
    for (const pitch of index ? [...pitches, fresh] : pitches) {
      const note = new model.Note()
      note.octave = Math.floor(pitch / 12)
      note.tone = pitch % 12
      note.isTieDestination = !!index && pitch !== fresh
      beat.addNote(note)
    }
  }
  score.finish(new engine.Settings())
  return score
}

it.each([[[60], 61], [[60, 64, 67, 70], 74]])('reserves the GP storage strings of tied keys %j while adding %i', (held, fresh) => {
  const original = keyboardChord(held, fresh)
  const editor = open(studioGp(engine, zip, original))
  const check = (bytes, pitch) => {
    const [, beat] = staff(raw(bytes)).bars[0].voices[0].beats
    expect(new Set(beat.notes.map(n => n.string)).size).toBe(held.length + 1)
    for (const note of beat.notes.filter(n => n.isTieDestination)) {
      expect(note.string).toBe(note.tieOrigin.string)
      expect(note.realValue).toBe(note.tieOrigin.realValue)
    }
    const archive = open(bytes)
    expect(staff(archive.current.score).isStringed).toBe(false)
    const attacks = midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
    expect(attacks.map(n => [n.pitch, n.start, n.duration]).sort((a, b) => a[0] - b[0]))
      .toEqual([...held.map(key => [key, 0, 3840]), [pitch, 1920, 1920]])
  }
  check(editor.current.bytes, fresh)
  const note = staff(editor.current.score).bars[0].voices[0].beats[1].notes.find(n => !n.isTieDestination)
  editor.edit(editPitch({ ...at, beat: 1, note: note.index }, 'move', { midi: fresh + 1 }))
  check(editor.current.bytes, fresh + 1)
  editor.undo()
  check(editor.current.bytes, fresh)
  expect(staff(original).bars[0].voices[0].beats[1].notes.every(n => n.isPiano)).toBe(true)
})

it('refuses to overlap seven keys with a continuing tie in a six-string GP representation', () => {
  const source = keyboardChord([48, 52, 55, 59, 60, 64], 67)
  expect(() => studioGp(engine, zip, source)).toThrow(/성부/)
  expect(staff(source).bars[0].voices[0].beats[1].notes.every(n => n.isPiano)).toBe(true)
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
