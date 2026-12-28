// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { studioGp } from '../../../../tools/alphatex/studio-web/gp-staff-input.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { writeTrackTranspose } from '../../../../tools/alphatex/studio-web/gp-track-transpose.mjs'
import { append, attr, children, field, gpPlace, one, property, refs, setProperty, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const open = source => openGpArchive(source, { engine, zip })
const saved = editor => open(editor.current.bytes)
const piano = '\\staff{score} \\tuning piano \\instrument 0 '
const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const part = (tree, index = 0) => tree.row('Tracks', tree.order[index])
const note = ({ current }, pos = {}) => noteAt(current.score, { ...at, ...pos })
const place = ({ tree, score }, pos = {}) => gpPlace(tree, score, { ...at, ...pos })
const pitch = (head, name = 'TransposedPitch') => one(property(head, name), 'Pitch')
const xml = (editor, pos = {}, name) => pitch(place(editor.current, pos).head, name)
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
  .map(n => [n.track, n.pitch, n.start, n.duration, n.velocity])

function spelling(editor, pos) {
  const point = xml(editor, pos)
  return [textOf(point, 'Step'), textOf(point, 'Accidental'), Number(textOf(point, 'Octave'))]
}

function expectDisplay(editor, pos, value) {
  const [step, sign, octave] = spelling(editor, pos)
  const letter = { C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 }
  const delta = { bb: -2, b: -1, '': 0, '#': 1, x: 2 }
  expect(octave * 12 + letter[step] + delta[sign]).toBe(value)
  expect(note(editor, pos).displayValueWithoutBend).toBe(value)
}

it('writes a B-flat instrument with a name and volume in one edit and keeps the concert keys, MIDI and undo', () => {
  const editor = open('\\track "Part" ' + piano + ':1 c4 | :1 d4 | :1 e4 \\track "Other" \\instrument 25 :1 0.1 | r | r')
  editor.edit(setMeasure({ ...at, bar: 1 }, { key: -3, minor: true }))
  editor.edit(setMeasure({ ...at, bar: 2 }, { key: 1 }))
  const original = editor.current, bytes = original.bytes.slice(), played = heard(editor)
  const actual = [0, 1, 2].map(bar => xml(editor, { bar }, 'ConcertPitch'))
  expect(note(editor).realValue).toBe(60)
  editor.edit(setTrack(at, { name: 'Reed', transpose: -2, volume: 11 }))
  const copy = saved(editor), { tree, score } = copy.current
  const shift = one(part(tree), 'Transpose')
  expect([textOf(shift, 'Octave'), textOf(shift, 'Chromatic')]).toEqual(['-1', '10'])
  expect(score.tracks[0].name).toBe('Reed')
  expect(score.tracks[0].playbackInfo.volume).toBe(11)
  const staff = score.tracks[0].staves[0]
  expect(staff.displayTranspositionPitch).toBe(-2)
  expect(staff.bars.map(bar => [bar.keySignature, bar.keySignatureType])).toEqual([[2, 0], [-1, 1], [3, 0]])
  expect(spelling(copy)).toEqual(['D', '', 5])
  for (const [bar, before] of actual.entries()) {
    expect(xml(copy, { bar }, 'ConcertPitch').isEqualNode(before)).toBe(true)
    expect(one(tree.masters[bar], 'Key').isEqualNode(one(original.tree.masters[bar], 'Key'))).toBe(true)
    expectDisplay(copy, { bar }, noteAt(original.score, { ...at, bar }).realValue + 2)
  }
  expect(note(copy, { track: 1 }).displayValueWithoutBend).toBe(noteAt(original.score, { ...at, track: 1 }).displayValueWithoutBend)
  expect(heard(copy)).toEqual(played)
  expect(original.bytes).toEqual(bytes)
  editor.undo()
  expect(editor.current.score.tracks[0].name).toBe('Part')
  expect(note(editor).displayValueWithoutBend).toBe(60)
  expect(heard(editor)).toEqual(played)
  editor.redo()
  expectDisplay(saved(editor), {}, 62)
  expect(heard(editor)).toEqual(played)
})

it('keeps G, C and A minor in the file and MIDI while a B3 instrument reads A-flat, D-flat and B-flat minor', () => {
  const source = open('\\track "Wind" ' + piano + ':1 r | :2 c4 b3 | :1 r ' +
    '\\track "Other" \\instrument 25 :1 0.1 | :1 r | :1 r')
  source.edit(setMeasure(at, { key: 1, minor: false }))
  source.edit(setMeasure({ ...at, bar: 2 }, { key: 0, minor: true }))
  const path = 'Content/private.bin', attachment = Uint8Array.of(0, 33, 255)
  const editor = open(zip.zipSync({ ...zip.unzipSync(source.current.bytes), [path]: attachment }, { level: 0 }))
  const original = editor.current, bytes = original.bytes.slice(), played = heard(editor)
  const keys = (archive, track = 0) => archive.current.score.tracks[track].staves[0].bars
    .map(bar => [bar.keySignature, bar.keySignatureType])
  const concert = [[1, 0], [0, 0], [0, 1]], written = [[-4, 0], [-5, 0], [-5, 1]]
  const c = { bar: 1 }, b = { bar: 1, beat: 1 }
  expect(keys(editor)).toEqual(concert)
  expect([note(editor, c).realValue, note(editor, b).realValue]).toEqual([60, 59])

  editor.edit(setTrack(at, { transpose: -1 }))
  const copy = saved(editor), { tree, score } = copy.current
  const shift = one(part(tree), 'Transpose')
  expect([Number(textOf(shift, 'Octave')), Number(textOf(shift, 'Chromatic'))]).toEqual([-1, 11])
  expect(score.tracks[0].staves[0].displayTranspositionPitch).toBe(-1)
  expect(keys(copy)).toEqual(written)
  expect(keys(copy, 1)).toEqual(concert)
  expect(spelling(copy, c)).toEqual(['D', 'b', 5])
  expectDisplay(copy, c, 61)
  expectDisplay(copy, b, 60)
  for (const pos of [c, b]) {
    const before = pitch(place(original, pos).head, 'ConcertPitch')
    expect(xml(copy, pos, 'ConcertPitch').isEqualNode(before)).toBe(true)
    expect(note(copy, pos).realValue).toBe(noteAt(original.score, { ...at, ...pos }).realValue)
  }
  for (const [i, master] of tree.masters.entries())
    expect(one(master, 'Key').isEqualNode(one(original.tree.masters[i], 'Key'))).toBe(true)
  expect(part(tree, 1).isEqualNode(part(original.tree, 1))).toBe(true)
  expect(note(copy, { track: 1 })).toMatchObject({ string: 6, fret: 0, realValue: 64 })
  expect(zip.unzipSync(copy.current.bytes)[path]).toEqual(attachment)
  expect(heard(copy)).toEqual(played)
  // A lone wrong part would change the conductor key. A disagreement
  // with the second part would suppress all conductor key changes.
  for (const selection of [{ part: 0 }, {}]) {
    const result = copy.performance(selection)
    const changes = midiSourcePattern(importMidiSource(result.bytes)).events.filter(e => e.kind === 'meta' && e.type === 0x59)
    expect(changes.map(e => [e.tick, ...e.data])).toEqual(result.bars.map(({ tick, index }) => [tick, ...concert[index]]))
  }
  expect(original.bytes).toEqual(bytes)
  editor.undo()
  expect(editor.current.bytes).toEqual(bytes)
  expect(keys(editor)).toEqual(concert)
  expect(editor.dirty).toBe(false)
  const restored = editor.current
  expect(() => editor.edit((draft, score) => {
    const check = writeTrackTranspose(draft, score, 0, -1)
    return next => {
      next.score.tracks[0].staves[0].bars[1].keySignature = 6
      check(next)
    }
  })).toThrow(/2마디.*조표/)
  expect(editor.current).toBe(restored)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(keys(saved(editor))).toEqual(written)
  expect(heard(editor)).toEqual(played)
  copy.edit(setTrack(at, { transpose: 0 }))
  expect(keys(saved(copy))).toEqual(concert)
  expectDisplay(copy, c, 60)
  expect(heard(copy)).toEqual(played)
})

it('writes every staff, chord and voice while separating shared GPIF rows from the neighboring part', () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Upper" ' + piano + ':1 (c4 e4) | :1 d4 ' +
    '\\track "Other" ' + piano + ':1 (c4 e4) | :1 d4 ' +
    '\\track "Lower" ' + piano + ':1 c3 | :1 c3', new engine.Settings())
  const model = input.readScore()
  model.tracks[0].addStaff(model.tracks.pop().staves[0])
  // Keep both grand staff rows addressable by pitch after GP export.
  const editor = open(studioGp(engine, zip, model))
  expect(editor.current.score.tracks[0].staves.map(staff => staff.isStringed)).toEqual([false, false])
  editor.edit((tree, score) => {
    const shared = (track, bar) => place({ tree, score }, { track, bar })
    tree.setLinks(shared(1, 0).line, 'Beats', refs(shared(0, 0).line, 'Beats'))
    tree.setLinks(shared(1, 1).pulse, 'Notes', refs(shared(0, 1).pulse, 'Notes'))
  })
  editor.edit(editBeat(at, 'voice', { duration: 'Half' }))
  editor.edit(editPitch({ ...at, voice: 1 }, 'add', { midi: 67 }))
  const original = editor.current, played = heard(editor)
  const positions = [{}, { note: 1 }, { voice: 1 }, { staff: 1 }, { bar: 1 }, { bar: 1, staff: 1 }]
  const others = [0, 1].map(bar => place(original, { track: 1, bar }).head)
  for (const [bar, head] of others.entries()) expect(head).toBe(place(original, { bar }).head)
  editor.edit(setTrack({ ...at, staff: 1 }, { transpose: 2 }))
  const copy = saved(editor), staves = copy.current.score.tracks[0].staves
  expect(staves.map(staff => staff.displayTranspositionPitch)).toEqual([2, 2])
  expect(staves.map(staff => staff.bars[0].keySignature)).toEqual([-2, -2])
  expect(spelling(copy, { staff: 1 })).toEqual(['B', 'b', 3])
  expect(note(copy, { staff: 1 }).accidentalMode).toBe(engine.model.NoteAccidentalMode.ForceFlat)
  for (const pos of positions) expectDisplay(copy, pos, noteAt(original.score, { ...at, ...pos }).realValue - 2)
  for (const [bar, head] of others.entries()) {
    const held = place(copy.current, { track: 1, bar }).head
    expect(held.isEqualNode(head)).toBe(true)
    expect(attr(held, 'id')).not.toBe(attr(place(copy.current, { bar }).head, 'id'))
  }
  expect(heard(copy)).toEqual(played)
})

it('keeps the capo, ties, ottavas and natural and artificial harmonics while changing only the displayed pitch', () => {
  const editor = open('\\track "Guitar" \\instrument 25 :4 0.1 0.1 r r | :2 7.2 3.3')
  const harmonic = { ...at, bar: 1 }, artificial = { ...harmonic, beat: 1 }
  editor.edit(tree => {
    const staff = one(one(part(tree), 'Staves'), 'Staff')
    setProperty(staff, 'CapoFret', 'Fret', 2)
    field(tree.at(tree.masters[1], 'Bars', 0, true), 'Ottavia', '8vb')
  })
  editor.edit(tieForward(at))
  editor.edit(setMark(harmonic, 'Ottavia', '8va'))
  editor.edit(setMark(harmonic, 'HarmonicType', 'Natural'))
  editor.edit(setMark(artificial, 'HarmonicType', 'Artificial'))
  const original = editor.current, played = heard(editor)
  const staff = original.score.tracks[0].staves[0]
  expect(staff.displayTranspositionPitch).toBe(-12)
  expect(note(editor).realValue).toBe(66)
  editor.edit(setTrack(at, { transpose: -10 }))
  const copy = saved(editor)
  expect(copy.current.score.tracks[0].staves[0].capo).toBe(2)
  expect(note(copy).tieDestination).toBe(note(copy, { beat: 1 }))
  for (const pos of [at, { ...at, beat: 1 }, harmonic, artificial]) {
    const before = noteAt(original.score, pos)
    const after = note(copy, pos)
    expectDisplay(copy, pos, before.displayValueWithoutBend - 2)
    expect([after.realValue, after.realValueWithoutHarmonic, after.string, after.fret, after.harmonicType, after.harmonicValue])
      .toEqual([before.realValue, before.realValueWithoutHarmonic, before.string, before.fret, before.harmonicType, before.harmonicValue])
    expect(xml(copy, pos, 'ConcertPitch').isEqualNode(pitch(place(original, pos).head, 'ConcertPitch'))).toBe(true)
  }
  expect(heard(copy)).toEqual(played)
})

it('retains an enharmonic flat on an octave shift and writes a missing pitch from the stored sound', () => {
  const editor = open('\\track "Guitar" \\instrument 25 :2 2.1 0.2')
  editor.edit((tree, score) => {
    const current = { tree, score }, first = pitch(place(current).head)
    field(first, 'Step', 'G')
    field(first, 'Accidental', 'b')
    const second = place(current, { beat: 1 }).head
    property(second, 'TransposedPitch').remove()
    append(second, 'UnknownMark', 'retain')
  })
  const played = heard(editor)
  editor.edit(setTrack(at, { transpose: 0 }))
  const copy = saved(editor)
  expect(spelling(copy)).toEqual(['G', 'b', 5])
  expect(note(copy).accidentalMode).toBe(engine.model.NoteAccidentalMode.ForceFlat)
  expectDisplay(copy, { beat: 1 }, 59)
  expect(textOf(place(copy.current, { beat: 1 }).head, 'UnknownMark')).toBe('retain')
  expect(heard(copy)).toEqual(played)
})

it('keeps B-sharp and C-flat on the correct side of the written octave boundary', () => {
  const editor = open(piano + ':2 c4 b3')
  editor.edit((tree, score) => {
    for (const [beat, step, sign, height] of [[0, 'B', '#', 4], [1, 'C', 'b', 5]]) {
      const item = pitch(place({ tree, score }, { beat }).head)
      field(item, 'Step', step)
      field(item, 'Accidental', sign)
      field(item, 'Octave', height)
    }
  })
  editor.edit(setTrack(at, { transpose: -12 }))
  const copy = saved(editor)
  expect(spelling(copy)).toEqual(['B', '#', 5])
  expect(spelling(copy, { beat: 1 })).toEqual(['C', 'b', 6])
  expectDisplay(copy, {}, 72)
  expectDisplay(copy, { beat: 1 }, 71)
})

it('accepts both ends of the C2–B6 range, including a missing Transpose, and transposes a silent part', () => {
  const editor = open(piano + ':1 c4')
  editor.edit(setMeasure(at, { key: 1 }))
  editor.edit(tree => { one(part(tree), 'Transpose').remove() })
  const played = heard(editor)
  for (const semitones of [-24, 35]) {
    editor.edit((tree, score) => writeTrackTranspose(tree, score, 0, semitones))
    const copy = saved(editor)
    expectDisplay(copy, {}, 60 - semitones)
    expect(copy.current.score.tracks[0].staves[0].displayTranspositionPitch).toBe(semitones)
    expect(heard(copy)).toEqual(played)
  }
  const silent = open(piano + ':1 r')
  silent.edit(setTrack(at, { transpose: -2 }))
  const staff = saved(silent).current.score.tracks[0].staves[0]
  expect(staff.displayTranspositionPitch).toBe(-2)
  expect(staff.bars[0].keySignature).toBe(2)
  expect(staff.bars[0].voices[0].beats[0].isRest).toBe(true)
})

it('rejects percussion, malformed pitch and transpose fields and unsupported values without consuming redo', () => {
  const kit = open('\\instrument percussion :1 38')
  expect(() => kit.edit(setTrack(at, { transpose: 2 }))).toThrow(/타악기/)
  expect(kit.dirty).toBe(false)
  const guitar = open('\\instrument 25 :1 0.1')
  guitar.edit(tree => {
    const strings = children(one(part(tree), 'Staves'), 'Staff')[0]
    setProperty(strings, 'PartialCapoFret', 'Fret', 2)
    setProperty(strings, 'PartialCapoStringFlags', 'Bitset', '100000')
  })
  const originalGuitar = guitar.current
  expect(() => guitar.edit(setTrack(at, { transpose: -10 }))).toThrow(/부분 카포/)
  expect(guitar.current).toBe(originalGuitar)
  const editor = open(piano + ':1 c4')
  editor.edit(setTrack(at, { transpose: -2 }))
  editor.undo()
  const original = editor.current
  for (const offset of [-25, 36, -0.5, NaN, Infinity, '2', null])
    expect(() => editor.edit(setTrack(at, { transpose: offset }))).toThrow()
  for (const index of [-1, 1, '0'])
    expect(() => editor.edit((tree, score) => writeTrackTranspose(tree, score, index, 2))).toThrow()
  for (const damage of [
    ({ part }) => append(part, 'PartSounding'),
    ({ part }) => append(part, 'Transpose'),
    ({ part }) => append(one(part, 'Transpose'), 'Chromatic', '0'),
    ({ part }) => append(one(part, 'Transpose'), 'Unknown'),
    ({ part }) => field(one(part, 'Transpose'), 'Octave', '1.1'),
    ({ part }) => field(one(part, 'Transpose'), 'Chromatic', 'two'),
    ({ part }) => field(one(part, 'Transpose'), 'Chromatic', '1'),
    ({ master }) => append(master, 'Key'),
    ({ pulse }) => append(pulse, 'Notes', textOf(pulse, 'Notes')),
    ({ head }) => append(head, 'Properties'),
    ({ head }) => one(head, 'Properties').append(property(head, 'TransposedPitch').cloneNode(true)),
    ({ head }) => one(head, 'Properties').append(property(head, 'ConcertPitch').cloneNode(true)),
    ({ head }) => append(property(head, 'TransposedPitch'), 'Pitch'),
    ({ head }) => append(pitch(head), 'Accidental', '#'),
    ({ head }) => field(pitch(head), 'Accidental', '?'),
    ({ head }) => append(pitch(head), 'Unknown'),
    ({ head }) => field(pitch(head), 'Step', 'Z'),
    ({ head }) => field(pitch(head), 'Octave', '0x2'),
  ]) {
    expect(() => editor.edit((tree, score) => {
      damage(place({ tree, score }))
      return writeTrackTranspose(tree, score, 0, 2)
    })).toThrow()
    expect(editor.current).toBe(original)
  }
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expectDisplay(editor, {}, 62)
})

it('rejects conflicting staff offsets instead of silently replacing the lower staff', () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "First" ' + piano + ':1 c4 \\track "Second" ' + piano + ':1 c3', new engine.Settings())
  const model = input.readScore()
  model.tracks[0].addStaff(model.tracks.pop().staves[0])
  const editor = open(new engine.exporter.Gp7Exporter().export(model))
  // The reader has created just one staff before the Staves element.
  editor.edit(tree => {
    const target = part(tree), transpose = one(target, 'Transpose')
    field(transpose, 'Octave', -1)
    target.insertBefore(transpose, one(target, 'Staves'))
  })
  const original = editor.current
  expect(original.score.tracks[0].staves.map(s => s.displayTranspositionPitch)).toEqual([-12, 0])
  expect(() => editor.edit(setTrack(at, { transpose: 2 }))).toThrow(/보표마다/)
  expect(editor.current).toBe(original)
})

it('cancels the entire edit if the reader loses a written pitch, concert pitch, key or sounding note', () => {
  const editor = open(piano + ':1 c4'), before = editor.current
  for (const corrupt of [
    ({ head }) => field(pitch(head), 'Step', 'C'),
    ({ head }) => field(pitch(head, 'ConcertPitch'), 'Step', 'D'),
    ({ head }) => setProperty(head, 'Octave', 'Number', 6),
    ({ master }) => field(one(master, 'Key'), 'AccidentalCount', 1),
    ({ part }) => field(one(part, 'Transpose'), 'Chromatic', 7),
  ]) {
    expect(() => editor.edit((tree, score) => {
      const check = writeTrackTranspose(tree, score, 0, -2)
      corrupt(place({ tree, score }))
      return check
    })).toThrow()
    expect(editor.current).toBe(before)
  }
  expect(() => editor.edit((tree, score) => {
    const check = writeTrackTranspose(tree, score, 0, -2)
    return next => {
      next.score.tracks[0].staves[0].bars[0].keySignature = 0
      check(next)
    }
  })).toThrow(/1마디.*조표/)
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
})

it('keeps both concert spellings of each ambiguous written B key through a GP edit and undo', () => {
  const keys = [5, 6, 7, -7, -6, -5]
  const editor = open(piano + keys.map(() => ':1 c4').join(' | '))
  editor.edit((tree, score) => {
    for (const [bar, key] of keys.entries()) setMeasure({ ...at, bar }, { key, minor: bar % 3 === 1 })(tree, score)
  })
  const pitches = heard(editor)
  editor.edit(setTrack(at, { transpose: -1 }))
  const original = editor.current.bytes.slice()
  const written = editor.current.score.tracks[0].staves[0]
  expect(written.bars.map(b => b.keySignature)).toEqual([0, 1, 2, 0, 1, 2])
  function check(active, expected) {
    const { bytes, bars } = active.performance({ part: 0 })
    const changes = midiSourcePattern(importMidiSource(bytes)).events.filter(e => e.kind === 'meta' && e.type === 0x59)
    expect(changes.map(e => [e.tick, ...e.data])).toEqual(
      bars.map(({ tick, index }) => [tick, expected[index] & 255, Number(index % 3 === 1)]))
    expect(heard(active)).toEqual(pitches)
  }
  check(saved(editor), keys)
  editor.edit(setMeasure(at, { key: -7 }))
  check(saved(editor), [-7, ...keys.slice(1)])
  editor.undo()
  expect(editor.current.bytes).toEqual(original)
  check(editor, keys)
  editor.redo()
  check(editor, [-7, ...keys.slice(1)])
})
