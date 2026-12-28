// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { scorePerformance } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { one, setProperty } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { exportMusicXml } from '../../../../tools/alphatex/studio-web/musicxml-export.mjs'

const piano = '\\staff{score} \\tuning piano \\instrument 0 '
const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const read = bytes => engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
const staffOf = (score, track = 0, staff = 0) => score.tracks[track].staves[staff]
const first = (staff, bar = 0) => staff.bars[bar].voices[0].beats[0].notes[0]
const attacks = midi => midiSourcePattern(midi).notes.map(n => [n.track, n.start, n.pitch])
function heard(score) {
  const { midi } = scorePerformance(engine, { score, settings: new engine.Settings() })
  return attacks(midi)
}
function exchange(score, compressed = false) {
  const bytes = exportMusicXml(score, { engine, zip, compressed })
  const data = compressed ? zip.unzipSync(bytes)['score.musicxml'] : bytes
  const doc = new DOMParser().parseFromString(zip.strFromU8(data), 'application/xml')
  expect(doc.querySelector('parsererror')).toBeNull()
  return { bytes, doc, score: read(bytes) }
}
const values = (node, selector) => [...node.querySelectorAll(selector)].map(e => e.textContent)
const interval = element => ['diatonic', 'chromatic', 'octave-change'].map(tag =>
  element.querySelector(tag)?.textContent ?? null)

it.each([false, true])('writes D for sounding C on a B-flat part and keeps the capo separate, compressed %s', compressed => {
  const editor = open('\\track "Wind" ' + piano + ':1 c4 | :1 d4 ' +
    '\\track "Guitar" \\instrument 25 :1 0.1 | :1 1.1 ' +
    '\\track "Kit" \\instrument percussion :1 38 | :1 38')
  editor.edit(setMeasure({ ...at, bar: 1 }, { key: -3, minor: true }))
  editor.edit(setTrack(at, { transpose: -2 }))
  editor.edit(tree => {
    const guitar = tree.row('Tracks', tree.order[1])
    setProperty(one(one(guitar, 'Staves'), 'Staff'), 'CapoFret', 'Fret', 2)
  })
  const source = editor.current, original = source.bytes.slice()
  const played = attacks(importMidiSource(editor.performance().bytes))
  const { doc, bytes, score } = exchange(source.score, compressed)
  const [wind, guitar, kit] = doc.querySelectorAll('part')
  expect(values(wind, 'key > fifths')).toEqual(['2', '-1'])
  expect(values(wind, 'key > mode')).toEqual(['major', 'minor'])
  expect(interval(wind)).toEqual(['-1', '-2', null])
  expect(values(wind, 'pitch > step')).toEqual(['D', 'E'])
  expect(values(wind, 'pitch > octave')).toEqual(['4', '4'])
  expect(wind.querySelectorAll('transpose')).toHaveLength(1)
  expect(wind.querySelector('transpose').hasAttribute('number')).toBe(false)
  expect(interval(guitar)).toEqual(['0', '0', '-1'])
  expect(values(guitar, 'staff-tuning > tuning-octave')).toEqual(['2', '2', '3', '3', '3', '4'])
  expect(values(guitar, 'capo')).toEqual(['2'])
  expect(values(guitar, 'pitch > octave')).toEqual(['5', '5'])
  expect(values(guitar, 'technical > fret')).toEqual(['0', '1'])
  expect(values(guitar, 'technical > string')).toEqual(['1', '1'])
  expect([...guitar.querySelector('attributes').children].map(e => e.localName))
    .toEqual(['divisions', 'key', 'time', 'clef', 'staff-details', 'transpose'])
  expect(kit.querySelector('transpose')).toBeNull()
  expect(kit.querySelectorAll('unpitched')).toHaveLength(2)
  for (const reopened of [score, open(bytes).current.score]) {
    expect(first(staffOf(reopened))).toMatchObject({ realValue: 60, displayValueWithoutBend: 62 })
    expect(first(staffOf(reopened, 1))).toMatchObject({ realValue: 66, string: 6, fret: 0 })
    expect(staffOf(reopened).displayTranspositionPitch).toBe(-2)
    expect(staffOf(reopened).bars.map(b => b.keySignature)).toEqual([2, -1])
    expect(heard(reopened)).toEqual(played)
  }
  expect(editor.current).toBe(source)
  expect(source.bytes).toEqual(original)
})

function plain(notes) {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(notes, new engine.Settings())
  return input.readScore()
}

it('numbers keys and transpositions independently, including a change confined to the lower staff', () => {
  const source = plain('\\track "Upper" ' + piano + ':1 c4 | :1 d4 \\track "Lower" ' + piano + ':1 c3 | :1 d3')
  const upper = staffOf(source), lower = staffOf(source, 1)
  source.tracks[0].addStaff(source.tracks.pop().staves[0])
  upper.displayTranspositionPitch = -14
  lower.displayTranspositionPitch = 3
  for (const bar of upper.bars) bar.keySignature = 2
  lower.bars[0].keySignature = -3
  lower.bars[1].keySignature = -1
  const { doc, score } = exchange(source)
  const ids = tag => [...doc.querySelectorAll(tag)].map(e => e.getAttribute('number'))
  expect(ids('key')).toEqual(['1', '2', '2'])
  expect(ids('transpose')).toEqual(['1', '2'])
  expect([...doc.querySelectorAll('transpose')].map(interval)).toEqual([['-1', '-2', '-1'], ['2', '3', null]])
  const notes = [...doc.querySelectorAll('measure')][0].querySelectorAll('note')
  expect(values(notes[0], 'step, octave, staff')).toEqual(['D', '5', '1'])
  expect(values(notes[1], 'step, octave, staff')).toEqual(['A', '2', '2'])
  expect(score.tracks[0].staves.map(s => first(s).realValue)).toEqual([60, 48])
  expect(score.tracks[0].staves.map(s => s.bars.map(b => b.keySignature))).toEqual([[2, 2], [-3, -1]])
})

it('applies clef octaves only to the stave and restores ordinary clefs after a double octave', () => {
  const score = plain(piano + ':1 c4 | :1 c4 | :1 c4 | :1 c4 | :1 c4 | :1 c4')
  const { _15ma, _8va, Regular, _8vb, _15mb } = engine.model.Ottavia
  const clefs = [_15ma, _15ma, Regular, _8va, _8vb, _15mb]
  staffOf(score).bars.forEach((bar, i) => { bar.clefOttava = clefs[i] })
  const result = exchange(score)
  expect(values(result.doc, 'clef-octave-change')).toEqual(['2', '1', '-1', '-2'])
  expect(result.doc.querySelectorAll('clef')).toHaveLength(5)
  expect(result.doc.querySelector('transpose')).toBeNull()
  expect(values(result.doc, 'pitch > octave')).toEqual(clefs.map(() => '4'))
  expect(staffOf(result.score).bars.map(b => b.clefOttava)).toEqual(clefs)
  expect(clefs.map((_, i) => first(staffOf(result.score), i).realValue)).toEqual(clefs.map(() => 60))
})

it('spells B-sharp and C-flat across the octave boundary while keeping an explicit enharmonic', () => {
  const score = plain(piano + ':1 c4 | :1 b3 | :1 c#4')
  const staff = staffOf(score)
  staff.bars[0].keySignature = 7
  staff.bars[1].keySignature = -7
  first(staff).accidentalMode = first(staff, 1).accidentalMode = engine.model.NoteAccidentalMode.Default
  first(staff, 2).accidentalMode = engine.model.NoteAccidentalMode.ForceFlat
  const result = exchange(score)
  expect([...result.doc.querySelectorAll('pitch')].map(p => values(p, 'step, alter, octave')))
    .toEqual([['B', '1', '3'], ['C', '-1', '4'], ['D', '-1', '4']])
  expect(heard(result.score)).toEqual(heard(score))
})

it('writes octave nine beyond the MIDI range and refuses a written octave outside MusicXML', () => {
  const score = plain(piano + ':1 a8')
  const staff = staffOf(score)
  staff.displayTranspositionPitch = -12
  expect(values(exchange(score).doc, 'pitch > octave')).toEqual(['9'])
  staff.displayTranspositionPitch = -24
  expect(() => exchange(score)).toThrow(/기보 옥타브 10/)
  staff.displayTranspositionPitch = -1.5
  expect(() => exchange(score)).toThrow(/이조 간격/)
})

it('encodes open strings after sound transposition separately from the written pitch', () => {
  const score = plain('\\instrument 25 :1 0.1')
  const staff = staffOf(score)
  staff.transpositionPitch = 2
  staff.displayTranspositionPitch = -12
  const { doc, score: copy } = exchange(score)
  expect(values(doc, 'staff-tuning[line="6"] > tuning-step')).toEqual(['D'])
  expect(values(doc, 'pitch > step, pitch > octave')).toEqual(['D', '5'])
  expect(first(staffOf(copy))).toMatchObject({ realValue: 62, fret: 0, string: 6 })
})

it.each([
  [s => { s.displayTranspositionPitch = 0 }, '기보 이조'],
  [s => { s.bars[0].keySignature = -1 }, '조표'],
  [s => { s.bars[0].clefOttava = engine.model.Ottavia._15mb }, '음자리표'],
  [s => { s.tuning[5] -= 1 }, '조율'],
])('rejects changed part settings even when every attack still sounds the same (%s)', (change, cause) => {
  const score = plain('\\instrument 25 :1 0.1')
  staffOf(score).displayTranspositionPitch = -12
  const ScoreLoader = { loadScoreFromBytes(bytes) {
    const copy = read(bytes)
    change(staffOf(copy))
    return copy
  } }
  const altered = { ...engine, importer: { ScoreLoader } }
  expect(() => exportMusicXml(score, { engine: altered, zip, compressed: false })).toThrow(cause)
})
