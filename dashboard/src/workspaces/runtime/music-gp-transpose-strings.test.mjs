// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { tunings } from '../../../../tools/alphatex/studio-sheet.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { markNotation } from '../../../../tools/alphatex/studio-web/gp-notation.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { atDiagram, setDiagram } from '../../../../tools/alphatex/studio-web/gp-scale-data.mjs'
import { attr, child, gpPlace, property, setProperty, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { planTuning, retuneStaff } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'
import { instrumentNodes, tuningLabel, writtenInstrument } from '../../../../tools/alphatex/studio-web/gp-transpose-instrument.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const open = source => openGpArchive(source, { engine, zip })
const guitar = notes => open('\\track "Guitar" \\instrument 25 ' + notes)
const saved = editor => open(editor.current.bytes)
const note = ({ current }, pos = at) => noteAt(current.score, pos)
const head = ({ current }, pos = at) => gpPlace(current.tree, current.score, pos).head
const info = ({ current }, pos = at) => writtenInstrument(current.tree, current.score, pos)
const labelOf = ({ current }, pos = at) => tuningLabel(current.tree, current.score, pos)
const preview = ({ current }, options, pos = at) => planTuning(current.tree, current.score, pos, options)
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes)).notes
  .map(n => [n.track, n.start, n.duration, n.pitch, n.velocity])
const strings = [...tunings.Guitar, 35, 30, 25, 20]
const original = { tuning: tunings.Guitar, capo: 0, keep: 'pitch' }
const seven = { ...original, tuning: strings.slice(0, 7) }

it.each([3, 4, 5, 6, 7, 8, 9, 10])('saves %i strings from the bass side with no visible move on the top string', count => {
  const editor = guitar(':1 3.1')
  const before = heard(editor)
  const tuning = strings.slice(0, count), label = count + '줄 연습'
  const plan = preview(editor, { ...original, tuning, label, frets: 19 })
  expect(plan).toMatchObject({ pitches: 0, positions: 0, sample: undefined })
  editor.edit(plan.change)
  const copy = saved(editor)
  const { stave } = instrumentNodes(copy.current.tree, at)
  expect(info(copy)).toEqual({ tuning, capo: 0, frets: 19 })
  expect(labelOf(copy)).toBe(label)
  expect(note(copy)).toMatchObject({ string: count, fret: 3, realValue: 67 })
  expect(heard(copy)).toEqual(before)
  expect(textOf(property(stave, 'Tuning'), 'Pitches').split(' ').map(Number)).toEqual([...tuning].reverse())
  expect(textOf(property(stave, 'PartialCapoStringFlags'), 'Bitset')).toBe('0'.repeat(count))
  expect(Number(textOf(property(head(copy), 'String'), 'String'))).toBe(count - 1)
})

it('keeps a shared GP note on the other staff and restores both the original bytes and the edited copy', () => {
  const source = open('\\track "Pair" {instrument 25} ' +
    '\\staff {score tabs} \\tuning (E4 B3 G3 D3 A2 E2) :1 3.1 | ' +
    '\\staff {score tabs} \\tuning (E4 B3 G3 D3 A2 E2) :1 3.1 |')
  const second = { ...at, staff: 1 }
  source.edit((tree, score) => {
    const shared = gpPlace(tree, score, at).head
    tree.setLinks(gpPlace(tree, score, second, 'beat').pulse, 'Notes', [attr(shared, 'id')])
  })
  const editor = saved(source)
  const bytes = editor.current.bytes.slice(), first = info(editor), firstLabel = labelOf(editor)
  expect(head(editor)).toBe(head(editor, second))
  const settings = { ...seven, tuning: [...seven.tuning], capo: 2, keep: 'frets', frets: 5, label: '아래 보표' }
  expect(() => editor.edit((tree, score) => {
    const check = retuneStaff(second, settings)(tree, score)
    setProperty(instrumentNodes(tree, at).stave, 'FretCount', 'Fret', first.frets + 1)
    return check
  })).toThrow(/다시 연/)
  expect(() => editor.edit((tree, score) => {
    const check = retuneStaff(second, settings)(tree, score)
    setProperty(gpPlace(tree, score, at, 'note').head, 'Fret', 'Fret', 4)
    return check
  })).toThrow(/음표나 음가/)
  expect(editor.current.bytes).toEqual(bytes)
  expect(editor.canUndo).toBe(false)
  const plan = preview(editor, settings, second)
  expect(plan).toMatchObject({ pitches: 1, positions: 0, sample: { before: 67, after: 69, string: 1, fret: 3 } })
  settings.tuning[0] = 10
  editor.edit(plan.change)
  const copy = saved(editor)
  expect(head(copy)).not.toBe(head(copy, second))
  expect(info(copy)).toEqual(first)
  expect(labelOf(copy)).toBe(firstLabel)
  expect(note(copy)).toMatchObject({ string: 6, fret: 3, realValue: 67 })
  expect(info(copy, second)).toEqual({ tuning: seven.tuning, capo: 2, frets: 5 })
  expect(note(copy, second)).toMatchObject({ string: 7, fret: 3, realValue: 69 })
  expect(heard(copy).map(n => n[3]).sort()).toEqual([67, 69])
  editor.undo()
  expect(editor.current.bytes).toEqual(bytes)
  expect(editor.dirty).toBe(false)
  expect(head(editor)).toBe(head(editor, second))
  editor.redo()
  expect(labelOf(editor, second)).toBe('아래 보표')
  expect(heard(editor)).toEqual(heard(copy))
  expect(() => editor.edit(plan.change)).toThrow(/악보가 바뀌었습니다/)
})

it('reports a removed string in the actual bar and moves the full tie when keeping pitch', () => {
  const editor = guitar(':1 0.1 | :1 5.6 | :1 5.6')
  const from = { ...at, bar: 1 }, to = { ...at, bar: 2 }
  editor.edit(tieForward(from))
  const before = editor.current, played = heard(editor)
  const five = { ...original, tuning: strings.slice(0, 5) }
  expect(() => editor.edit(retuneStaff(at, { ...five, keep: 'frets' }))).toThrow(/2마디.*6번 줄/)
  expect(editor.current).toBe(before)
  const plan = preview(editor, five)
  expect(plan).toMatchObject({ pitches: 0, positions: 2, sample: { bar: 1, string: 5, fret: 0 } })
  editor.edit(plan.change)
  const copy = saved(editor)
  expect(note(copy, from)).toMatchObject({ string: 1, fret: 0, realValue: 45 })
  expect(note(copy, to).tieOrigin).toBe(note(copy, from))
  expect(heard(copy)).toEqual(played)
})

it('reserves a ringing string and a sustained note in a separate voice while reducing the neck', () => {
  const ringing = guitar(':4 3.6 0.5 r r')
  ringing.edit(setMark(at, 'LetRing', true))
  const polyphonic = guitar(':1 3.6')
  const second = { ...at, voice: 1 }
  polyphonic.edit(editBeat(at, 'voice', { duration: 'Quarter' }))
  polyphonic.edit(editBeat(second, 'insert', { duration: 'Quarter' }))
  polyphonic.edit(editPitch({ ...second, beat: 1 }, 'add', { string: 5, fret: 0 }))
  for (const editor of [ringing, polyphonic]) {
    const before = editor.current, played = heard(editor)
    expect(() => editor.edit(retuneStaff(at, { ...original, tuning: [64, 59, 40] }))).toThrow(/서로 다른 줄/)
    expect(editor.current).toBe(before)
    editor.edit(retuneStaff(at, { ...original, tuning: [64, 45, 40] }))
    const copy = saved(editor)
    expect(heard(copy)).toEqual(played)
    expect(note(copy)).toMatchObject({ string: 1, fret: 3 })
    expect(note(copy, { ...at, beat: 1, voice: editor === ringing ? 0 : 1 })).toMatchObject({ string: 2, fret: 0 })
  }
})

it('repositions a high fret under a shorter neck and allows only open notes when capo equals the final fret', () => {
  const editor = guitar(':1 8.2')
  const before = heard(editor)
  const short = { ...original, capo: 3, frets: 3 }
  expect(() => editor.edit(retuneStaff(at, { ...short, keep: 'frets' }))).toThrow(/1마디.*마지막 프렛/)
  editor.edit(retuneStaff(at, short))
  const copy = saved(editor)
  expect(info(copy)).toMatchObject({ capo: 3, frets: 3 })
  expect(note(copy)).toMatchObject({ string: 6, fret: 0, realValue: 67 })
  expect(heard(copy)).toEqual(before)
})

it('preserves an imported out-of-range note on rename, but checks it when extending a short neck', () => {
  const editor = guitar(':1 8.2')
  editor.edit(tree => { setProperty(instrumentNodes(tree, at).stave, 'FretCount', 'Fret', 3) })
  const before = heard(editor)
  editor.edit(retuneStaff(at, { ...original, label: '원래 운지' }))
  const renamed = saved(editor)
  expect(labelOf(renamed)).toBe('원래 운지')
  expect(note(renamed).beat.voice.bar.staff.tuningName).toBe('원래 운지')
  expect(info(renamed).frets).toBe(3)
  expect(note(renamed)).toMatchObject({ string: 5, fret: 8, realValue: 67 })
  expect(() => editor.edit(retuneStaff(at, { ...original, frets: 4, keep: 'frets' }))).toThrow(/마지막 프렛/)
  editor.edit(retuneStaff(at, { ...original, frets: 4 }))
  const copy = saved(editor)
  expect(note(copy)).toMatchObject({ string: 6, fret: 3, realValue: 67 })
  expect(labelOf(copy)).toBe('원래 운지')
  expect(heard(copy)).toEqual(before)
})

it('renames and clears an inherited tuning without conflating the preset name with the label', () => {
  const editor = guitar(':1 2.3')
  editor.edit(tree => {
    const { part, stave } = instrumentNodes(tree, at)
    for (const key of ['Tuning', 'FretCount', 'PartialCapoStringFlags'])
      child(part, 'Properties').appendChild(property(stave, key))
  })
  const label = '  네 번째 & <연습> ]]>  '
  const played = heard(editor)
  editor.edit(retuneStaff(at, { ...original, label }))
  const renamed = saved(editor)
  expect(labelOf(renamed)).toBe(label)
  expect(note(renamed).beat.voice.bar.staff.tuningName).toBe(label)
  expect(heard(renamed)).toEqual(played)
  renamed.edit(retuneStaff(at, { ...seven, frets: 20 }))
  const wider = saved(renamed)
  const { part, stave } = instrumentNodes(wider.current.tree, at)
  for (const owner of [part, stave]) {
    expect(textOf(property(owner, 'Tuning'), 'Label')).toBe(label)
    expect(textOf(property(owner, 'Tuning'), 'LabelVisible')).toBe('true')
  }
  expect(info(wider)).toMatchObject({ tuning: seven.tuning, frets: 20 })
  expect(heard(wider)).toEqual(played)
  wider.edit(retuneStaff(at, { ...seven, label: '' }))
  const cleared = saved(wider)
  expect(labelOf(cleared)).toBe('')
  expect(textOf(property(instrumentNodes(cleared.current.tree, at).stave, 'Tuning'), 'LabelVisible')).toBe('false')
  expect(() => cleared.edit(retuneStaff(at, { ...seven, label: '' }))).toThrow()
  expect(cleared.canUndo).toBe(false)
})

it('retains name-only chord symbols but protects the open, stopped and skipped strings of an offset shape', () => {
  const editor = guitar(':1 0.1')
  editor.edit(setChord(at, { name: 'Em' }))
  editor.edit(retuneStaff(at, seven))
  expect(note(saved(editor)).beat.chord.name).toBe('Em')
  editor.undo()
  const shape = { name: 'Em', strings: [0, 8, 9, 9, 7, -1], firstFret: 7,
    fingers: ['', 'Middle', 'Pinky', 'Ring', 'Index', ''] }
  editor.edit(setChord(at, shape))
  const before = editor.current
  for (const settings of [seven, { ...original, tuning: [63, 59, 55, 50, 45, 40] }, { ...original, frets: 8 }])
    expect(() => editor.edit(retuneStaff(at, settings))).toThrow(/코드 도표.*Em/)
  expect(editor.current).toBe(before)
  editor.edit(retuneStaff(at, { ...original, tuning: tunings['Drop D'], frets: 9 }))
  const copy = saved(editor)
  expect(note(copy).beat.chord).toMatchObject({ name: 'Em', firstFret: 7, strings: shape.strings })
  expect(info(copy)).toMatchObject({ tuning: tunings['Drop D'], frets: 9 })
})

it('keeps compatible scale points on their beats and reports any incompatible diagram, barre or dead slap', () => {
  const editor = guitar(':1 3.1 | :1 0.1')
  const second = { ...at, bar: 1 }
  const diagram = { name: '개방현', strings: 6, first: 0, frets: 5, vertical: false, markers: true,
    points: [{ string: 1, fret: 0, text: 'E', symbol: 'diamond', fill: '#104879', ink: '#ffffff' }] }
  editor.edit(setDiagram(second, diagram))
  for (const settings of [seven, { ...original, capo: 1 }, { ...original, frets: 3 }])
    expect(() => editor.edit(retuneStaff(at, settings))).toThrow(/2마디.*음계도/)
  editor.edit(retuneStaff(at, { ...original, tuning: tunings['Drop D'] }))
  const copy = saved(editor)
  expect(atDiagram(copy.current.tree, copy.current.score, second)).toEqual(diagram)
  copy.edit(setDiagram(second, null))
  copy.edit(markNotation(at, 'barre', { shape: 'half', fret: 3 }))
  expect(() => copy.edit(retuneStaff(at, seven))).toThrow(/1마디.*바레/)
  expect(() => copy.edit(retuneStaff(at, { ...original, frets: 2 }))).toThrow(/1마디.*바레/)
  copy.undo()
  copy.edit(setMark(second, 'DeadSlapped', true))
  expect(() => copy.edit(retuneStaff(at, seven))).toThrow(/2마디.*슬랩/)
})

it('refuses active or ambiguous partial capo masks at track scope even with a neutral staff mask', () => {
  const editor = guitar(':1 0.1')
  for (const mask of ['000001', '00000?', '']) {
    editor.edit(tree => {
      const { part } = instrumentNodes(tree, at)
      setProperty(part, 'PartialCapoStringFlags', 'Bitset', mask)
    })
    const before = editor.current
    expect(() => editor.edit(retuneStaff(at, seven))).toThrow(/부분 카포/)
    expect(editor.current).toBe(before)
  }
})

it('refuses missing strings, impossible neck limits, malformed labels and changes that fail the reopen check', () => {
  const editor = guitar(':1 0.1')
  editor.edit(retuneStaff(at, seven))
  editor.undo()
  const before = editor.current
  for (const patch of [{ tuning: [64, 59] }, { tuning: [...strings, 15] }, { tuning: [127, 44, 39], capo: 1 },
    { tuning: [64, 55, 43.5] }, { capo: 3, frets: 2 }, { frets: 0 }, { frets: 128 }, { frets: 7.5 },
    { label: null }, { label: '둘\n셋' }, { label: ' ' }, { label: '끝\u0000' }, { label: '\ud800' }])
    expect(() => editor.edit(retuneStaff(at, { ...original, ...patch }))).toThrow()
  const plan = preview(editor, { ...seven, frets: 20, label: '변경' })
  for (const [key, tag, value] of [['FretCount', 'Fret', 21], ['Tuning', 'Label', '다름'],
    ['Tuning', 'LabelVisible', 'false'], ['PartialCapoStringFlags', 'Bitset', '000000']]) {
    expect(() => editor.edit((tree, score) => {
      const verify = plan.change(tree, score)
      setProperty(instrumentNodes(tree, at).stave, key, tag, value)
      return verify
    })).toThrow(/다시 연/)
  }
  expect(editor.current).toBe(before)
  expect(editor.dirty).toBe(false)
  expect(editor.canUndo).toBe(false)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(info(editor).tuning).toEqual(seven.tuning)
})
