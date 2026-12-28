// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourceFromEvents, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { writeGpScore } from '../../../../tools/alphatex/studio-gp-writer.mjs'
import { emptySheet, tunings } from '../../../../tools/alphatex/studio-sheet.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { editPitch } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'

const note = (pitch, tick, duration) => ({ pitch, tick, duration, velocity: 88 })
const part = (id, staff, notes, program = 0) => ({
  id, name: id, notes, channel: 0, program, transcription: { staff, dotted: true, triplets: true, voices: true },
})
const song = (...tracks) => ({
  title: '채보', kind: 'midi', ppq: 960, ticks: 3840,
  tempos: [{ tick: 0, bpm: 100 }], meters: [{ tick: 0, numerator: 4, denominator: 4 }],
  tracks, parts: [],
})
const open = bytes => openGpArchive(bytes, { engine, zip })
const played = archive => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
const staffOf = (score, index = 0) => score.tracks[index].staves[0]
const pitches = archive => played(archive).sort((a, b) => a.track - b.track).map(n => n.pitch)

it('writes selected clefs independently of the MIDI sound and keeps pitches editable in the reopened GP', () => {
  const input = song(
    part('High', 'treble', [note(96, 0, 960)], 25),
    part('Low', 'bass', [note(22, 0, 960)], 33),
    part('Auto', 'auto', [note(28, 0, 960)], 33),
    part('Tabs', 'tab', [note(64, 0, 960)]),
    { ...part('Drums', 'auto', [note(36, 0, 960)]), channel: 9 },
  )
  const before = structuredClone(input)
  const { score, bytes } = writeGpScore({ engine, zip }, input)
  const archive = open(bytes)
  expect(archive.current.bytes).toBe(bytes)
  const { G2, F4, Neutral } = engine.model.Clef
  for (const model of [score, archive.current.score]) {
    expect(model.tracks.map(track => track.playbackInfo.program)).toEqual([25, 33, 33, 0, 0])
    expect(model.tracks.map(track => track.staves[0].bars[0].clef)).toEqual([G2, F4, F4, G2, Neutral])
    expect(model.tracks.map(track => track.staves[0].showTablature)).toEqual([false, false, true, true, false])
    expect(staffOf(model, 2).tuning).toEqual(tunings.Bass)
    expect(staffOf(model, 3).tuning).toEqual(tunings.Guitar)
    expect(staffOf(model, 4).isPercussion).toBe(true)
  }
  expect(pitches(archive)).toEqual([96, 22, 28, 64, 36])
  expect(played(archive).find(n => n.track === 4).channel).toBe(9)
  archive.edit(editPitch({ track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }, 'move', { midi: 95 }))
  expect(pitches(open(archive.current.bytes))).toEqual([95, 22, 28, 64, 36])
  archive.undo()
  expect(archive.current.bytes).toBe(bytes)
  expect(pitches(archive)).toEqual([96, 22, 28, 64, 36])
  expect(input).toEqual(before)
})

it('keeps a chosen string and capo across voices, a bar tie and a change of meter and key', () => {
  const input = song(part('Lead', 'tab', [
    { ...note(66, 3360, 960), id: 'held' }, note(40, 3360, 480),
  ]))
  input.ticks = 6720
  input.meters.push({ tick: 3840, numerator: 3, denominator: 4 })
  input.midi = midiSourceFromEvents([
    { tick: 3840, kind: 'meta', type: 0x59, data: [255, 1] },
    { tick: 6720, kind: 'meta', type: 0x2f, data: [] },
  ], { ppq: input.ppq })
  input.sheet = { ...emptySheet, staves: [{
    id: 'Lead', instrument: { capo: 2, frets: 24, tuning: tunings['Drop D'], clef: 'treble8' },
    positions: [{ id: 'held', string: 2 }],
  }] }
  const archive = open(writeGpScore({ engine, zip }, input).bytes)
  const staff = staffOf(archive.current.score)
  expect(staff.capo).toBe(2)
  expect(staff.tuning).toEqual(tunings['Drop D'])
  const [start, next] = staff.bars
  expect(start.voices).toHaveLength(2)
  expect(start.voices[0].beats.at(-1).notes[0]).toMatchObject({ string: 5, fret: 5, isTieOrigin: true })
  expect(next.voices[0].beats[0].notes[0]).toMatchObject({ string: 5, fret: 5, isTieDestination: true })
  expect(next).toMatchObject({ keySignature: -1, keySignatureType: 1 })
  expect(archive.performance().bars.map(b => [b.tick, b.end])).toEqual([[0, 3840], [3840, 6720]])
  expect(played(archive).map(n => [n.start, n.pitch, n.duration])).toEqual([[3360, 40, 480], [3360, 66, 960]])
})

it('groups a chord, reuses a free voice and refuses a fifth simultaneous line without changing the source', () => {
  const input = song(part('Keys', 'treble', [
    note(60, 0, 1920), note(64, 0, 1920), note(67, 0, 960), note(70, 0, 480), note(72, 0, 240),
    note(74, 240, 240),
  ]))
  const archive = open(writeGpScore({ engine, zip }, input).bytes)
  const { voices } = staffOf(archive.current.score).bars[0]
  expect(voices).toHaveLength(4)
  expect(voices[0].beats[0].notes.map(n => n.realValue)).toEqual([60, 64])
  expect(voices[3].beats[1].notes[0].realValue).toBe(74)
  expect(played(archive)).toHaveLength(6)
  input.tracks[0].notes.push(note(76, 0, 120))
  const before = structuredClone(input)
  expect(() => writeGpScore({ engine, zip }, input)).toThrow(expect.objectContaining({
    cause: { kind: 'voices', track: 'Keys', tick: 0 },
  }))
  expect(input).toEqual(before)
  input.tracks[0].transcription.voices = false
  const { bytes } = writeGpScore({ engine, zip }, input)
  const combined = open(bytes)
  expect(staffOf(combined.current.score).bars[0].voices).toHaveLength(1)
  const heard = archive => played(archive).map(n => [n.pitch, n.start, n.duration]).sort((a, b) => a[0] - b[0])
  const expected = input.tracks[0].notes.map(n => [n.pitch, n.tick, n.duration])
  expect(heard(combined)).toEqual(expected)
  // Read the actual GP positions before the editor restores keyboard input.
  const raw = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  const { beats } = staffOf(raw).bars[0].voices[0]
  const attack = beats.find(beat => beat.playbackStart === 240)
  expect(new Set(attack.notes.map(n => n.string)).size).toBe(attack.notes.length)
  for (const head of attack.notes.filter(n => n.isTieDestination)) {
    expect(head.string).toBe(head.tieOrigin.string)
    expect(head.realValue).toBe(head.tieOrigin.realValue)
  }
  const move = attack.notes.find(n => n.realValue === 74 && !n.isTieDestination)
  combined.edit(editPitch({ track: 0, staff: 0, bar: 0, voice: 0, beat: attack.index, note: move.index },
    'move', { midi: 73 }))
  expect(heard(open(combined.current.bytes))).toEqual(expected.map(([pitch, ...rest]) => [pitch === 74 ? 73 : pitch, ...rest]))
  combined.undo()
  expect(heard(combined)).toEqual(expected)
})

it('retains unison attacks and their independent ties when separating keyboard voices', () => {
  const input = song(part('Keys', 'treble', [note(60, 3360, 960), note(60, 3360, 960), note(60, 3840, 960)]))
  const archive = open(writeGpScore({ engine, zip }, input).bytes)
  expect(staffOf(archive.current.score).bars[1].voices).toHaveLength(3)
  const attacks = played(archive)
  expect(attacks.map(n => [n.start, n.duration])).toEqual([[3360, 960], [3360, 960], [3840, 960]])
  expect(new Set(attacks.map(n => n.channel)).size).toBe(3)
})
