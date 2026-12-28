// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { standardFrets, tunings } from '../../../../tools/alphatex/studio-sheet.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { editPitch, noteAt, setTrill, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { child, children, field, gpPlace, one, property, setProperty, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { retuneStaff, transposeWritten } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'
import { writtenInstrument } from '../../../../tools/alphatex/studio-web/gp-transpose-instrument.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = source => open(String.raw`\track "Guitar" \instrument 25 ` + source)
const reopen = editor => open(editor.current.bytes)
const note = (editor, pos = {}) => noteAt(editor.current.score, { ...at, ...pos })
const tab = (editor, pos = at) => writtenInstrument(editor.current.tree, editor.current.score, pos)
const staffXml = tree => children(one(tree.row('Tracks', tree.order[0]), 'Staves'), 'Staff')[0]
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
  .map(n => [n.track, n.start, n.duration, n.pitch])
  .sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[3] - b[3])

it('transposes all voices in a backwards selection once without changing a shared chord or another track', () => {
  const editor = guitar(String.raw`:4 0.1 r r r | :4 (0.1 0.2) r r r
    \track "Other" \instrument 33 :4 0.4 r r r | :4 0.4 r r r`)
  editor.edit(setMark({ ...at, bar: 1 }, 'PalmMuted', true))
  editor.edit(editMeasure(1, 'duplicate'))
  editor.edit(editBeat(at, 'voice', { duration: 'Half' }))
  editor.edit(editPitch({ ...at, voice: 1 }, 'add', { string: 6, fret: 0 }))
  const before = heard(editor)
  const expected = before.map(([track, start, duration, pitch]) =>
    [track, start, duration, track === 0 && start < 8 * ticksPerQuarter ? pitch + 2 : pitch])
  editor.edit(transposeWritten({ ...at, anchor: 1 }, 2))
  const copy = reopen(editor)
  expect(heard(copy)).toEqual(expected)
  expect(note(copy)).toMatchObject({ realValue: 66, fret: 2 })
  expect(note(copy, { voice: 1 }).realValue).toBe(42)
  expect(note(copy, { bar: 1 })).toMatchObject({ fret: 2, isPalmMute: true })
  expect(note(copy, { bar: 1, note: 1 }).fret).toBe(2)
  expect(note(copy, { bar: 2 })).toMatchObject({ fret: 0, isPalmMute: true })
  expect(note(copy, { bar: 2, note: 1 }).fret).toBe(0)
  editor.undo()
  expect(heard(editor)).toEqual(before)
  editor.redo()
  expect(heard(editor)).toEqual(expected)
})

it('moves a tie to another string when the next chord needs its old one and refuses either half alone', () => {
  const editor = guitar(':1 7.6 | :1 (7.6 0.5)')
  editor.edit(tieForward(at))
  const before = editor.current
  for (const bar of [0, 1]) expect(() => editor.edit(transposeWritten({ ...at, bar }, -2))).toThrow(/붙임줄/)
  expect(editor.current).toBe(before)
  editor.edit(transposeWritten({ ...at, bar: 1, anchor: 0 }, -2))
  const copy = reopen(editor)
  const first = note(copy), tied = note(copy, { bar: 1 })
  expect(first).toMatchObject({ realValue: 45, string: 2, fret: 0 })
  expect(tied.tieOrigin).toBe(first)
  expect(tied).toMatchObject({ string: 2, fret: 0 })
  expect(note(copy, { bar: 1, note: 1 })).toMatchObject({ realValue: 43, string: 1, fret: 3 })
  expect(heard(copy).map(([, tick, , pitch]) => [tick, pitch])).toEqual([[0, 45], [4 * ticksPerQuarter, 43]])
})

it.each([['SlideOut', '1', 'slideTarget'], ['HopoOrigin', true, 'hammerPullDestination']])(
  'moves the two ends of %s together when the first fret falls below the open string', (key, value, link) => {
    const editor = guitar(':1 2.1 | :1 4.1')
    editor.edit(setMark(at, key, value))
    expect(() => editor.edit(transposeWritten(at, -3))).toThrow()
    editor.edit(transposeWritten({ ...at, anchor: 1 }, -3))
    const copy = reopen(editor)
    const first = note(copy), last = note(copy, { bar: 1 })
    expect(first[link]).toBe(last)
    expect(first.string).toBe(last.string)
    expect([first.realValue, last.realValue]).toEqual([63, 65])
  })

it('changes a whole staff from a single selected bar, either retaining frets or retaining every sounding key', () => {
  const editor = guitar(':4 3.1 r r r | :4 2.6 r r r')
  const original = heard(editor)
  const next = { tuning: tunings['Drop D'], capo: 2 }
  editor.edit(retuneStaff(at, { ...next, keep: 'frets' }))
  const frets = reopen(editor)
  expect(tab(frets)).toMatchObject(next)
  expect([note(frets).fret, note(frets, { bar: 1 }).fret]).toEqual([3, 2])
  expect(heard(frets).map(n => n[3])).toEqual([69, 42])
  editor.undo()
  expect(tab(editor)).toMatchObject({ tuning: tunings.Guitar, capo: 0 })
  expect(heard(editor)).toEqual(original)
  editor.edit(retuneStaff(at, { ...next, keep: 'pitch' }))
  const pitch = reopen(editor)
  expect(tab(pitch)).toMatchObject(next)
  expect([note(pitch).fret, note(pitch, { bar: 1 }).fret]).toEqual([1, 2])
  expect(heard(pitch)).toEqual(original)
})

it('keeps a sounding note within a shorter string set, including the exact last fret', () => {
  const editor = guitar(':4 0.1 r r r')
  const original = heard(editor)
  const settings = { tuning: tunings.Bass, capo: 1, frets: 21, keep: 'pitch' }
  editor.edit(retuneStaff(at, settings))
  const copy = reopen(editor)
  expect(tab(copy)).toEqual({ tuning: tunings.Bass, capo: 1, frets: 21 })
  expect(heard(copy)).toEqual(original)
  expect(note(copy)).toMatchObject({ string: 4, fret: 20, realValue: 64 })
  expect(() => copy.edit(retuneStaff(at, { ...settings, frets: 20 }))).toThrow(/1마디/)
})

it('does not change the other staff when a track has two independent tunings', () => {
  const editor = open(String.raw`\track "Pair" {instrument 25}
    \staff {score tabs} \tuning (E4 B3 G3 D3 A2 E2) :4 0.6 r r r |
    \staff {score tabs} \tuning (E4 B3 G3 D3 A2 E2) :4 0.6 r r r |`)
  const second = { ...at, staff: 1 }
  editor.edit(retuneStaff(second, { tuning: tunings['Drop D'], capo: 0, keep: 'pitch' }))
  const copy = reopen(editor)
  expect(tab(copy).tuning).toEqual(tunings.Guitar)
  expect(tab(copy, second).tuning).toEqual(tunings['Drop D'])
  expect(note(copy).fret).toBe(0)
  expect(note(copy, second)).toMatchObject({ fret: 2, realValue: 40 })
})

it('respects track-level GPIF tuning and capo when the file omits a fret count', () => {
  const editor = guitar(':1 0.6')
  editor.edit(tree => {
    const stave = staffXml(tree)
    const target = child(tree.row('Tracks', tree.order[0]), 'Properties')
    for (const key of ['CapoFret', 'Tuning']) target.appendChild(property(stave, key))
    property(stave, 'FretCount').remove()
  })
  expect(tab(editor).frets).toBe(standardFrets)
  editor.edit(retuneStaff(at, { tuning: tunings['Drop D'], capo: 1, keep: 'pitch' }))
  const copy = reopen(editor)
  expect(tab(copy)).toMatchObject({ tuning: tunings['Drop D'], capo: 1 })
  expect(note(copy)).toMatchObject({ fret: 1, realValue: 40 })
  const stave = staffXml(copy.current.tree)
  expect(property(stave, 'CapoFret')).toBeUndefined()
  expect(property(stave, 'Tuning')).toBeUndefined()
})

it('keeps a custom tuning label and preserves each brushed attack when the closest strings are reversed', () => {
  const editor = guitar(':4 (0.1 0.2){bd 120} r r r')
  editor.edit(tree => {
    const stave = staffXml(tree)
    setProperty(stave, 'FretCount', 'Fret', 4)
    field(property(stave, 'Tuning'), 'Label', '연습용')
  })
  const original = editor.current, performance = heard(editor)
  expect(performance[0][1]).toBeLessThan(performance[1][1])
  const change = tuning => retuneStaff(at, { tuning, capo: 0, keep: 'pitch' })
  expect(() => editor.edit(change([59, 64, 54, 50, 45, 40]))).toThrow(/스트로크/)
  expect(editor.current).toBe(original)
  editor.edit(change([59, 64, 55, 50, 45, 40]))
  const copy = reopen(editor)
  expect(heard(copy)).toEqual(performance)
  expect(note(copy).string).toBe(5)
  expect(note(copy, { note: 1 }).string).toBe(4)
  expect(copy.current.score.tracks[0].staves[0].tuningName).toBe('연습용')
})

it('rejects an unreachable chord even if its individual notes fit and leaves redo available', () => {
  const editor = guitar(':4 3.1 r r r | :4 (3.6 0.5) r r r')
  editor.edit(transposeWritten(at, 1))
  editor.undo()
  const before = editor.current
  expect(() => editor.edit(retuneStaff(at, { tuning: tunings.Guitar, capo: 1, keep: 'pitch' }))).toThrow(/2마디/)
  expect(editor.current).toBe(before)
  expect(editor.dirty).toBe(false)
  expect(editor.canUndo).toBe(false)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(note(editor).fret).toBe(4)
})

it('reserves a string until a sustained note in another voice has ended', () => {
  const editor = guitar(':1 3.6')
  const second = { ...at, voice: 1 }
  editor.edit(editBeat(at, 'voice', { duration: 'Quarter' }))
  editor.edit(editBeat(second, 'insert', { duration: 'Quarter' }))
  editor.edit(editPitch({ ...second, beat: 1 }, 'add', { string: 5, fret: 0 }))
  const before = editor.current
  expect(() => editor.edit(retuneStaff(at, { tuning: tunings.Guitar, capo: 1, keep: 'pitch' }))).toThrow()
  expect(editor.current).toBe(before)
})

it('uses the declared last fret from the nut and protects a partial capo', () => {
  const editor = guitar(':4 5.1 r r r')
  editor.edit(tree => { setProperty(staffXml(tree), 'FretCount', 'Fret', 5) })
  expect(tab(editor).frets).toBe(5)
  const before = editor.current
  expect(() => editor.edit(transposeWritten(at, 1))).toThrow()
  const next = { tuning: tunings.Guitar, capo: 1 }
  expect(() => editor.edit(retuneStaff(at, { ...next, keep: 'frets' }))).toThrow()
  expect(editor.current).toBe(before)
  editor.edit(retuneStaff(at, { ...next, keep: 'pitch' }))
  expect(note(reopen(editor))).toMatchObject({ realValue: 69, fret: 4 })
  editor.edit(tree => {
    setProperty(staffXml(tree), 'PartialCapoFret', 'Fret', 2)
    setProperty(staffXml(tree), 'PartialCapoStringFlags', 'Bitset', '100000')
  })
  expect(() => editor.edit(transposeWritten(at, -1))).toThrow(/부분 카포/)
})

it('keeps the octave marking and instrument transpose when moving unfretted notes', () => {
  const editor = open(String.raw`\track "Keys" \staff{score} \tuning piano \instrument 0 \displaytranspose 12 :4 c4 r r r`)
  editor.edit(setMark(at, 'Ottavia', '8va'))
  const before = note(editor)
  expect(tab(editor)).toBeNull()
  editor.edit(transposeWritten(at, 2))
  const copy = reopen(editor)
  expect(note(copy).realValue).toBe(before.realValue + 2)
  expect(note(copy).displayValueWithoutBend).toBe(before.displayValueWithoutBend + 2)
  expect(heard(copy)[0][3]).toBe(before.realValue + 2)
  const { head } = gpPlace(copy.current.tree, copy.current.score, at)
  expect(Number(textOf(property(head, 'Midi'), 'Number'))).toBe(before.realValue + 2)
})

it('shifts a trill with its note and does not silently move the node of a natural harmonic', () => {
  const editor = guitar(':4 3.1 r r r | :4 12.1 r r r')
  editor.edit(setTrill(at, 69))
  editor.edit(transposeWritten(at, 2))
  expect(note(reopen(editor))).toMatchObject({ realValue: 69, trillValue: 71 })
  const harmonic = { ...at, bar: 1 }
  editor.edit(setMark(harmonic, 'HarmonicType', 'Natural'))
  const before = editor.current
  expect(() => editor.edit(transposeWritten(harmonic, 1))).toThrow()
  expect(editor.current).toBe(before)
})

it('refuses incomplete edits, invalid settings, disconnected repeat marks and percussion', () => {
  const editor = guitar(':4 0.1 r r r | :1 r')
  const before = editor.current
  for (const step of [0, 0.5, NaN, 127, -127]) expect(() => editor.edit(transposeWritten(at, step))).toThrow()
  for (const anchor of [-1, 2]) expect(() => editor.edit(transposeWritten({ ...at, anchor }, 1))).toThrow()
  expect(() => editor.edit(transposeWritten({ ...at, bar: 1 }, 1))).toThrow()
  const original = { tuning: tunings.Guitar, capo: 0, keep: 'pitch' }
  for (const change of [{}, { keep: 'wrong' }, { capo: -1 }, { tuning: [64, 59] }, { capo: 128 }])
    expect(() => editor.edit(retuneStaff(at, { ...original, ...change }))).toThrow()
  expect(editor.current).toBe(before)
  editor.edit((tree, score) => { field(gpPlace(tree, score, { ...at, bar: 1 }, 'bar').measure, 'SimileMark', 'Simple') })
  expect(() => editor.edit(transposeWritten(at, 1))).toThrow(/반복/)
  const kit = open(String.raw`\instrument percussion :1 38`)
  expect(() => kit.edit(transposeWritten(at, 1))).toThrow()
  expect(() => kit.edit(retuneStaff(at, original))).toThrow()
  expect(kit.dirty).toBe(false)
})
