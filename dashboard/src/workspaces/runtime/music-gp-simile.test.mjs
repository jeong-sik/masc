// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter as q } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setMark, setPitchCurve } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { setAutomation, setBeatText, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { editSimile } from '../../../../tools/alphatex/studio-web/gp-simile.mjs'
import { field, gpPlace, refs } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { exportMusicXml } from '../../../../tools/alphatex/studio-web/musicxml-export.mjs'

const { None, Simple, FirstOfDouble, SecondOfDouble } = engine.model.SimileMark
const at = (bar, overrides) => ({ track: 0, staff: 0, bar, voice: 0, beat: 0, note: 0, ...overrides })
const open = source => openGpArchive(source, { engine, zip })
const guitar = body => open('\\track "Lead" \\instrument 25 ' + body)
const saved = editor => open(editor.current.bytes)
const bars = (editor, staff = 0) => editor.current.score.tracks[0].staves[staff].bars
const signs = (editor, staff) => bars(editor, staff).map(bar => bar.simileMark)
const line = (editor, bar, voice = 0) => bars(editor)[bar].voices[voice].beats
const edit = (editor, index, action, staff = 0) => editor.edit(editSimile(at(index, { staff }), action, engine.model))
const midi = editor => midiSourcePattern(importMidiSource(editor.performance().bytes))
const notes = editor => midi(editor).notes.map(n => [n.start, n.pitch, n.duration, n.velocity])
  .sort(([a, x], [b, y]) => a - b || x - y)
const attacks = editor => notes(editor).map(([tick, key]) => [tick, key])
const wheel = editor => midi(editor).events.filter(e => e.kind === 'channel' && e.bytes[0] >> 4 === 14)
  .map(e => [e.tick, ...e.bytes])

function markInFile(editor, index, mark) {
  editor.edit((tree, score) => { field(gpPlace(tree, score, at(index), 'bar').measure, 'SimileMark', mark) })
}

function refuses(editor, index, action, reason = Error) {
  const before = editor.current, undo = editor.canUndo, redo = editor.canRedo
  const bytes = before.bytes.slice()
  expect(() => edit(editor, index, action)).toThrow(reason)
  expect(editor.current).toBe(before)
  expect(editor.current.bytes).toEqual(bytes)
  expect(editor.canUndo).toBe(undo)
  expect(editor.canRedo).toBe(redo)
}

it('plays the preceding measure, clears only the sign and restores each change in one undo', () => {
  const editor = guitar(':1 0.1 | :1 r')
  const bytes = editor.current.bytes.slice()
  edit(editor, 1, 'single')
  const copy = saved(editor)
  expect(signs(copy)).toEqual([None, Simple])
  expect(bars(copy)[1].isEmpty).toBe(true)
  expect(line(copy, 1)[0].isEmpty).toBe(true)
  expect(attacks(copy)).toEqual([[0, 64], [4 * q, 64]])
  editor.undo()
  expect(editor.current.bytes).toEqual(bytes)
  expect(line(editor, 1)[0].isFullBarRest).toBe(true)
  editor.redo()
  edit(editor, 1, 'clear')
  expect(signs(saved(editor))).toEqual([None, None])
  expect(bars(editor)[1].isEmpty).toBe(true)
  expect(attacks(editor)).toEqual([[0, 64]])
  editor.undo()
  expect(attacks(editor)).toEqual(attacks(copy))
})

it('expands a chain across both voices, preserving GP fingering, bends and independent later edits', () => {
  const editor = guitar('\\voice :4 (0.1 3.2) r 0.1 r | :1 r | :1 r ' +
    '\\voice :2 0.6 r | :1 r | :1 r')
  editor.edit(setMark(at(0), 'Dynamic', 'FF'))
  editor.edit(setMark(at(0, { voice: 1 }), 'PalmMuted', true))
  editor.edit(setPitchCurve(at(0), false, { start: 0, peak: 4, end: 0, from: 40, to: 60 }))
  editor.edit(setBeatText(at(0), 'A', '아'))
  editor.edit(setMeasure(at(2), { numerator: 8, denominator: 8, section: 'B' }))
  editor.edit(setAutomation(at(2), 'Tempo', 0, 93, false, '2'))
  edit(editor, 1, 'single')
  edit(editor, 2, 'single')
  const before = saved(editor)
  expect(signs(before)).toEqual([None, Simple, Simple])
  expect(wheel(before).some(([, , , high]) => high !== 64)).toBe(true)
  refuses(editor, 1, 'clear')
  edit(editor, 1, 'expand')
  expect(signs(saved(editor))).toEqual([None, None, Simple])
  expect(notes(editor)).toEqual(notes(before))
  edit(editor, 2, 'expand')
  const expanded = saved(editor)
  expect(signs(expanded)).toEqual([None, None, None])
  expect(notes(expanded)).toEqual(notes(before))
  expect(wheel(expanded)).toEqual(wheel(before))
  const master = expanded.current.score.masterBars[2]
  expect(master).toMatchObject({ timeSignatureNumerator: 8, timeSignatureDenominator: 8, section: { text: 'B' } })
  expect(master.tempoAutomations.map(a => a.value)).toContain(93)
  for (const i of [0, 1, 2]) {
    const [chord] = line(expanded, i)
    expect(chord.notes.map(n => [n.string, n.fret])).toEqual([[6, 0], [5, 3]])
    expect(chord).toMatchObject({ dynamics: engine.model.DynamicValue.FF, text: 'A', lyrics: ['아'] })
    expect(line(expanded, i, 1)[0].notes[0]).toMatchObject({ realValue: 40, isPalmMute: true })
  }
  editor.edit(editPitch(at(2, { beat: 2 }), 'move', { string: 1, fret: 2 }))
  editor.edit(editBeat(at(1, { beat: 2 }), 'rhythm', { duration: 'Eighth' }))
  editor.edit(setMark(at(1, { voice: 1 }), 'PalmMuted', false))
  editor.edit(setBeatText(at(2), 'C', '오'))
  const changed = saved(editor)
  expect([0, 1, 2].map(i => line(changed, i)[2].notes[0].fret)).toEqual([0, 0, 2])
  expect([0, 1, 2].map(i => line(changed, i)[2].duration)).toEqual([4, 8, 4])
  expect([0, 1, 2].map(i => line(changed, i, 1)[0].notes[0].isPalmMute)).toEqual([true, false, true])
  expect([0, 1, 2].map(i => line(changed, i)[0].lyrics[0])).toEqual(['아', '아', '오'])
})

it('expands or clears both halves from the second sign, retaining an internal tie and playback repeats', () => {
  const editor = guitar(':1 0.1 | :4 0.1 r r r | :1 r | r')
  editor.edit(tieForward(at(0)))
  editor.edit(setMeasure(at(2), { start: true }))
  editor.edit(setMeasure(at(3), { times: 2 }))
  edit(editor, 2, 'double')
  const marked = saved(editor)
  expect(signs(marked)).toEqual([None, None, FirstOfDouble, SecondOfDouble])
  expect(marked.performance().bars.map(b => b.index)).toEqual([0, 1, 2, 3, 2, 3])
  expect(attacks(marked)).toEqual([[0, 64], [8 * q, 64], [16 * q, 64]])
  edit(editor, 3, 'expand')
  const copy = saved(editor)
  expect(signs(copy)).toEqual([None, None, None, None])
  expect(line(copy, 3)[0].notes[0].tieOrigin).toBe(line(copy, 2)[0].notes[0])
  expect(line(copy, 1)[0].notes[0].tieOrigin).toBe(line(copy, 0)[0].notes[0])
  expect(notes(copy)).toEqual(notes(marked))
  editor.undo()
  expect(signs(editor)).toEqual(signs(marked))
  edit(editor, 3, 'clear')
  expect(signs(editor)).toEqual([None, None, None, None])
  expect(attacks(saved(editor))).toEqual([[0, 64]])
  editor.undo()
  expect(notes(editor)).toEqual(notes(marked))
  editor.redo()
  expect(attacks(editor)).toEqual([[0, 64]])
})

it('follows a single sign inside a two-bar pattern and unfolds each occurrence independently', () => {
  const editor = guitar(':1 0.1 | r | r | r')
  edit(editor, 1, 'single')
  edit(editor, 2, 'double')
  const played = notes(editor)
  edit(editor, 3, 'expand')
  expect(signs(editor)).toEqual([None, Simple, None, None])
  expect(notes(saved(editor))).toEqual(played)
  editor.edit(editPitch(at(2), 'move', { string: 1, fret: 2 }))
  const copy = saved(editor)
  expect(attacks(copy)).toEqual([[0, 64], [4 * q, 64], [8 * q, 66], [12 * q, 64]])
  expect(line(copy, 3)[0].notes[0].fret).toBe(0)
})

it('keeps a left-hand repeat separate from the right hand after GP, MusicXML and MXL imports', () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Piano" \\staff{score} \\tuning piano \\instrument acousticgrandpiano ' +
    ':1 c4 | d4 | e4 | f4 | g4 \\track "Bass" \\staff{score} \\tuning piano \\instrument acousticgrandpiano ' +
    ':2 (c3 g3) r | :1 d3 | r | r | c3', new engine.Settings())
  const score = input.readScore(), lower = score.tracks.pop().staves[0]
  score.tracks[0].addStaff(lower)
  for (const bar of lower.bars) bar.clef = engine.model.Clef.F4
  const editor = open(new engine.exporter.Gp7Exporter().export(score))
  const right = e => bars(e).map(bar => bar.voices[0].beats[0].notes[0].realValue)
  const upper = right(editor)
  edit(editor, 2, 'double', 1)
  const marked = saved(editor)
  for (const compressed of [false, true]) {
    const imported = open(exportMusicXml(marked.current.score, { engine, zip, compressed }))
    expect(signs(imported, 1)).toEqual([None, None, FirstOfDouble, SecondOfDouble, None])
    expect(signs(imported, 0)).toEqual(Array(5).fill(None))
    expect(right(imported)).toEqual(upper)
    expect(attacks(imported)).toEqual(attacks(marked))
  }
  edit(editor, 3, 'expand', 1)
  const copy = saved(editor)
  expect(right(copy)).toEqual(upper)
  expect(notes(copy)).toEqual(notes(marked))
  const left = bars(copy, 1)
  const first = bar => bar.voices[0].beats[0].notes.map(n => n.realValue)
  expect(first(left[2])).toEqual(first(left[0]))
  expect(first(left[3])).toEqual(first(left[1]))
  expect(left[2].clef).toBe(engine.model.Clef.F4)
})

it('keeps empty voice slots when expanding a repeat into a newly inserted GP measure', () => {
  const editor = guitar(':1 0.1')
  const third = at(0, { voice: 2 })
  editor.edit(editBeat(third, 'insert', { duration: 'Quarter' }))
  editor.edit(editPitch(third, 'add', { string: 6, fret: 0 }))
  editor.edit(editMeasure(0, 'insert'))
  edit(editor, 1, 'single')
  const { score, tree } = editor.current
  expect(refs(gpPlace(tree, score, at(1)).measure, 'Voices')).toEqual(['-1', '-1', '-1'])
  const played = notes(editor)
  edit(editor, 1, 'expand')
  const copy = saved(editor)
  expect(bars(copy)[1].voices.map(v => v.isEmpty)).toEqual([false, true, false])
  expect(line(copy, 1, 2)[0].notes[0].realValue).toBe(40)
  expect(notes(copy)).toEqual(played)
})

it('reads four GP slots with only one materialized voice and keeps pitches through expansion', () => {
  const editor = guitar(':1 0.1 | r')
  const original = editor.current.bytes.slice()
  editor.edit((tree, score) => {
    for (const index of [0, 1]) {
      const { measure } = gpPlace(tree, score, at(index), 'bar')
      tree.setLinks(measure, 'Voices', [refs(measure, 'Voices')[0], '-1', '-1', '-1'])
    }
    return editSimile(at(1), 'single', engine.model)(tree, score)
  })
  const marked = saved(editor)
  const { tree, score } = marked.current
  expect(refs(gpPlace(tree, score, at(1)).measure, 'Voices')).toEqual(Array(4).fill('-1'))
  expect(attacks(marked)).toEqual([[0, 64], [4 * q, 64]])
  edit(marked, 1, 'expand')
  const expanded = saved(marked)
  expect(line(expanded, 1)[0].notes[0]).toMatchObject({ string: 6, fret: 0 })
  expect(attacks(expanded)).toEqual(attacks(editor))
  editor.undo()
  expect(editor.current.bytes).toEqual(original)
})

it('rejects an occupied voice that has no slot and a slot that has no decoded voice', () => {
  for (const missing of ['slot', 'voice']) {
    const editor = guitar(missing === 'slot' ? ':1 0.1 | 2.1' : ':1 0.1 | r')
    const original = editor.current
    expect(() => editor.edit((tree, score) => {
      const { measure } = gpPlace(tree, score, at(1), 'bar')
      const first = refs(measure, 'Voices')[0]
      tree.setLinks(measure, 'Voices', missing === 'slot' ? ['-1'] : [first, '-1', '-1', first])
      return editSimile(at(1), 'single', engine.model)(tree, score)
    })).toThrow(/성부 위치/)
    expect(editor.current).toBe(original)
    expect(editor.canUndo).toBe(false)
  }
})

it('detects a changed string and fret even when the reopened pitch still matches', () => {
  const editor = guitar(':1 0.1 | r')
  edit(editor, 1, 'single')
  const before = editor.current
  expect(() => editor.edit((tree, score) => {
    const verify = editSimile(at(1), 'expand', engine.model)(tree, score)
    return next => {
      const note = next.score.tracks[0].staves[0].bars[1].voices[0].beats[0].notes[0]
      note.string = 5
      note.fret = 5
      expect(note.realValue).toBe(64)
      verify(next)
    }
  })).toThrow(/실음·운지/)
  expect(editor.current).toBe(before)
})

it('keeps drum articulation and channel when expanding a single repeat', () => {
  const editor = open('\\track "Kit" \\instrument percussion :1 38 | r')
  edit(editor, 1, 'single')
  const before = notes(editor)
  edit(editor, 1, 'expand')
  const copy = saved(editor)
  expect(notes(copy)).toEqual(before)
  expect(midi(copy).notes.map(n => [n.channel, n.pitch])).toEqual([[9, 38], [9, 38]])
})

it('reveals the original hidden head and lyric on clear and refuses to overwrite them on expansion', () => {
  const editor = guitar(':1 0.1 | 2.2')
  editor.edit(setBeatText(at(1), 'B', '오'))
  markInFile(editor, 1, 'Simple')
  expect(attacks(editor)).toEqual([[0, 64], [4 * q, 64]])
  refuses(editor, 1, 'expand')
  edit(editor, 1, 'clear')
  const copy = saved(editor)
  expect(line(copy, 1)[0]).toMatchObject({ text: 'B', lyrics: ['오'] })
  expect(attacks(copy)).toEqual([[0, 64], [4 * q, 61]])
})

it('rejects a partial double without hiding the first rest, notes, subdivisions or annotations', () => {
  for (const tail of ['2.1', ':4 r r r r', ':8 r']) refuses(guitar(':1 0.1 | 2.1 | r | ' + tail), 2, 'double')
  for (const change of [setBeatText(at(3), 'B'), setBeatText(at(3), undefined, '아'),
    setMark(at(3), 'PickStroke', 'Up'), setMark(at(3), 'Dynamic', 'PP'),
    (tree, score) => { field(gpPlace(tree, score, at(3), 'beat').pulse, 'Chord', '0') }]) {
    const editor = guitar(':1 0.1 | 2.1 | r | r')
    editor.edit(change)
    refuses(editor, 2, 'double')
    expect(signs(editor)).toEqual(Array(4).fill(None))
    expect(line(editor, 2)[0].isFullBarRest).toBe(true)
    markInFile(editor, 3, 'Simple')
    refuses(editor, 3, 'expand')
  }
})

it('rejects missing or broken references, mismatched lengths and an overflowing source', () => {
  const editor = guitar(':1 0.1 | r | r')
  for (const [index, action] of [[0, 'single'], [1, 'double'], [2, 'double'], [1, 'clear'], [2, 'expand'],
    [1, 'unknown'], [-1, 'single'], [3, 'single']]) refuses(editor, index, action)
  markInFile(editor, 2, 'FirstOfDouble')
  refuses(editor, 2, 'clear')
  refuses(editor, 2, 'expand')
  for (const body of [':1 r | r', ':1 0.1 | \\ts 3 4 :1 r', '\\ac :8 0.1 | :1 r', ':1 0.1 0.1 | r'])
    refuses(guitar(body), 1, 'single')
})

it.each([
  ['tieDestination', 'tieOrigin', 0, tieForward(at(0))],
  ['hammerPullDestination', 'hammerPullOrigin', 2, setMark(at(0), 'HopoOrigin', true)],
  ['slideTarget', 'slideOrigin', 2, setMark(at(0), 'SlideOut', '1')],
])('copies both ends of %s together and refuses to repeat just the arrival', (to, from, fret, change) => {
  const editor = guitar(':1 0.1 | ' + fret + '.1 | r | r')
  function checkPair(song, bar) {
    const origin = line(song, bar)[0].notes[0], target = line(song, bar + 1)[0].notes[0]
    expect(origin[to] === target).toBe(true)
    expect(target[from] === origin).toBe(true)
  }
  editor.edit(change)
  checkPair(editor, 0)
  refuses(editor, 2, 'single', /반복 범위/)
  editor.undo()
  expect(line(editor, 0)[0].notes[0][to]).toBeNull()
  editor.redo()
  checkPair(editor, 0)
  edit(editor, 2, 'double')
  const marked = saved(editor)
  edit(editor, 3, 'expand')
  const copy = saved(editor)
  checkPair(copy, 0)
  checkPair(copy, 2)
  expect(notes(copy)).toEqual(notes(marked))
  if (to === 'slideTarget') {
    const bends = wheel(marked)
    expect(bends.some(([tick, , , high]) => tick >= 8 * q && high !== 64)).toBe(true)
    expect(wheel(copy)).toEqual(bends)
  }
})

it('keeps the first beat of a repeated pattern attached to an incoming legato', () => {
  const editor = guitar('0.1.1{legatoorigin} | :1 2.1 | r | r')
  expect(line(editor, 1)[0].isLegatoDestination).toBe(true)
  refuses(editor, 2, 'single', /반복 범위/)
  edit(editor, 2, 'double')
  edit(editor, 2, 'expand')
  const copy = saved(editor)
  expect(line(copy, 2)[0].isLegatoOrigin).toBe(true)
  expect(line(copy, 3)[0].isLegatoDestination).toBe(true)
})

it('protects a tie across a different string and the empty destination on input and expansion', () => {
  const editor = guitar(':1 0.1 | 0.3 | r | 0.1{t}')
  const connected = song => line(song, 3)[0].notes[0].tieOrigin === line(song, 0)[0].notes[0]
  expect(connected(editor)).toBe(true)
  refuses(editor, 2, 'single', /반복 범위/)
  markInFile(editor, 2, 'Simple')
  expect(connected(editor)).toBe(true)
  refuses(editor, 2, 'expand', /반복 범위/)
  expect(connected(saved(editor))).toBe(true)
})

it('does not lengthen a ringing note or straighten swung eighths while expanding', () => {
  const ringing = guitar(':2 r 0.1 | :1 r | 0.2')
  ringing.edit(setMark(at(0, { beat: 1 }), 'LetRing', true))
  edit(ringing, 1, 'single')
  const before = notes(ringing)
  expect(() => edit(ringing, 1, 'expand')).toThrow(/렛 링/)
  expect(notes(ringing)).toEqual(before)
  const swung = guitar(':8 0.1 0.2 :4 r r r | :1 r')
  swung.edit(setMeasure(at(0), { feel: 'Triplet8th' }))
  edit(swung, 1, 'single')
  expect(attacks(swung)).toEqual([[0, 64], [2 * q / 3, 59], [4 * q, 64], [4 * q + 2 * q / 3, 59]])
  refuses(swung, 1, 'expand')
  swung.edit(setMeasure(at(1), { feel: 'Triplet8th' }))
  const marked = notes(swung)
  edit(swung, 1, 'expand')
  expect(notes(saved(swung))).toEqual(marked)
})

it('does not mask a GP sound change or reactivate it unexpectedly on expansion', () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Lead" \\instrument 25 :1 0.1 | r | 0.3', new engine.Settings())
  const score = input.readScore()
  const target = score.tracks[0].staves[0].bars[1].voices[0].beats[0]
  target.automations.push(engine.model.Automation.buildInstrumentAutomation(false, 0, 48))
  const editor = open(new engine.exporter.Gp7Exporter().export(score))
  const program = () => midi(editor).events.findLast(e =>
    e.tick <= 8 * q && e.kind === 'channel' && e.bytes[0] >> 4 === 12).bytes[1]
  expect(program()).toBe(48)
  refuses(editor, 1, 'single')
  markInFile(editor, 1, 'Simple')
  expect(program()).toBe(25)
  refuses(editor, 1, 'expand')
  edit(editor, 1, 'clear')
  expect(program()).toBe(48)
})

it('aborts a damaged reopened expansion without discarding the redo branch', () => {
  const editor = guitar(':1 0.1 | r')
  edit(editor, 1, 'single')
  edit(editor, 1, 'expand')
  editor.undo()
  const before = editor.current
  expect(() => editor.edit((tree, score) => {
    const verify = editSimile(at(1), 'expand', engine.model)(tree, score)
    tree.setLinks(gpPlace(tree, score, at(1), 'bar').measure, 'Voices', ['-1'])
    return verify
  })).toThrow()
  expect(editor.current).toBe(before)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(line(saved(editor), 1)[0].notes[0].realValue).toBe(64)
})
