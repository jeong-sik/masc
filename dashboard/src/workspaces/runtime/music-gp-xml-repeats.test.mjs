// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setAutomation, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { editPitch } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { gpPlace, refs } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { compareWrittenScore, exportMusicXml } from '../../../../tools/alphatex/studio-web/musicxml-export.mjs'
import { drumKey } from '../../../../tools/alphatex/studio-web/musicxml-note.mjs'

const { None, Simple, FirstOfDouble, SecondOfDouble } = engine.model.SimileMark
const at = bar => ({ track: 0, staff: 0, voice: 0, bar, beat: 0, note: 0 })
const open = source => openGpArchive(source, { engine, zip })
const read = source => engine.importer.ScoreLoader.loadScoreFromBytes(source, new engine.Settings())
const staves = (score, track = 0) => score.tracks[track].staves
const marks = staff => staff.bars.map(bar => bar.simileMark)
const heard = archive => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
  .map(n => [n.track, n.start, n.duration, n.pitch]).sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[3] - b[3])

function fixture(text, setup) {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(text, new engine.Settings())
  const score = input.readScore()
  setup(score)
  return open(new engine.exporter.Gp7Exporter().export(score))
}

function repeatedGuitar() {
  return fixture(String.raw`\track "Guitar" \instrument 25
    \voice :4 (0.1 3.2) r 0.1 r | :1 r | :1 r | :1 2.1
    \voice :2 0.6 r | :1 r | :1 r | :1 r`, score => {
    for (const bar of [1, 2]) staves(score)[0].bars[bar].simileMark = Simple
  })
}

function exportBoth(archive, compressed) {
  const source = archive.current, original = source.bytes.slice()
  const model = engine.model.JsonConverter.scoreToJson(source.score)
  const bytes = exportMusicXml(source.score, { engine, zip, compressed })
  const xml = compressed ? zip.unzipSync(bytes)['score.musicxml'] : bytes
  const doc = new DOMParser().parseFromString(zip.strFromU8(xml), 'application/xml')
  const signs = [...doc.querySelectorAll('measure > attributes > measure-style > measure-repeat')].map(node => {
    const measure = node.closest('measure')
    return [measure.parentElement.getAttribute('id'), Number(measure.getAttribute('number')), Number(node.parentElement.getAttribute('number')),
      node.getAttribute('type'), node.textContent, node.getAttribute('slashes')]
  })
  // Read the same document in a reader which ignores measure-repeat.
  for (const symbol of doc.querySelectorAll('measure-repeat')) symbol.remove()
  const literal = zip.strToU8(new XMLSerializer().serializeToString(doc))
  expect(archive.current).toBe(source)
  expect(archive.current.bytes).toEqual(original)
  expect(engine.model.JsonConverter.scoreToJson(source.score)).toBe(model)
  return { signs, score: read(bytes), plain: read(literal), saved: open(bytes), literal: open(literal) }
}

it.each([false, true])('keeps successive one-bar repeats, a chord and a second voice in both readings (MXL %s)', compressed => {
  const editor = repeatedGuitar()
  editor.edit(setAutomation(at(2), 'Tempo', 0, 92, false, '2'))
  const expected = heard(editor)
  const { signs, score, plain, saved, literal } = exportBoth(editor, compressed)
  expect(signs).toEqual([
    ['P1', 2, 1, 'start', '1', '1'],
    ['P1', 3, 1, 'stop', '', null], ['P1', 3, 1, 'start', '1', '1'],
    ['P1', 4, 1, 'stop', '', null],
  ])
  for (const withSymbols of [score, saved.current.score]) {
    expect(marks(staves(withSymbols)[0])).toEqual([None, Simple, Simple, None])
    expect(withSymbols.masterBars[2].tempoAutomations.map(a => a.value)).toContain(92)
  }
  const guitar = staves(plain)[0]
  expect(marks(guitar)).toEqual([None, None, None, None])
  for (const bar of [0, 1, 2]) {
    const [top, bottom] = guitar.bars[bar].voices
    expect(top.beats.map(b => [b.displayStart, b.notes.length])).toEqual([[0, 2], [960, 0], [1920, 1], [2880, 0]])
    expect(top.beats[0].notes.map(n => [n.string, n.fret])).toEqual([[6, 0], [5, 3]])
    expect(bottom.beats[0].notes[0].realValue).toBe(40)
    expect(bottom.beats[1]).toMatchObject({ displayStart: 1920, isRest: true })
  }
  expect(guitar.bars[3].voices[0].beats[0].notes[0].fret).toBe(2)
  expect(heard(saved)).toEqual(expected)
  expect(heard(literal)).toEqual(expected)
  expect(() => compareWrittenScore(editor.current.score, plain)).toThrow(/2마디/)
  editor.undo()
  expect(editor.canUndo).toBe(false)
})

it.each([false, true])('exports two complete two-bar repeats at the end without adding a bar or changing another part (MXL %s)', compressed => {
  const editor = fixture(String.raw`\track "Lead" \instrument 25 :2 1.1 r | :4 r 2.2 r r | :1 r | r | r | r
    \track "Low" \instrument 33 :1 0.4 | r | r | r | r | 0.4`, score => {
    const bars = staves(score)[0].bars
    for (const i of [2, 4]) {
      bars[i].simileMark = FirstOfDouble
      bars[i + 1].simileMark = SecondOfDouble
    }
  })
  editor.edit(setMeasure(at(2), { start: true }))
  editor.edit(setMeasure(at(3), { times: 2 }))
  const { signs, score, plain, saved, literal } = exportBoth(editor, compressed)
  expect(signs).toEqual([
    ['P1', 3, 1, 'start', '2', '2'],
    ['P1', 5, 1, 'stop', '', null], ['P1', 5, 1, 'start', '2', '2'],
  ])
  expect(marks(staves(score)[0])).toEqual([None, None, FirstOfDouble, SecondOfDouble, FirstOfDouble, SecondOfDouble])
  expect(marks(staves(score, 1)[0])).toEqual(Array(6).fill(None))
  expect(staves(plain)[0].bars.map(b => b.voices[0].beats.find(p => p.notes.length).displayStart))
    .toEqual([0, 960, 0, 960, 0, 960])
  expect(staves(plain, 1)[0].bars[0].voices[0].beats[0].notes[0].fret).toBe(0)
  for (const reopened of [saved, literal]) {
    expect(reopened.performance().bars.map(bar => bar.index)).toEqual([0, 1, 2, 3, 2, 3, 4, 5])
    expect(heard(reopened)).toEqual(heard(editor))
  }
})

it('resolves mixed patterns from the played bars even when the marked GP bars contain unrelated notes', () => {
  const pattern = [None, None, FirstOfDouble, SecondOfDouble, Simple, FirstOfDouble, SecondOfDouble]
  const editor = fixture(':1 r | 1.1 | 2.1 | 3.1 | 4.1 | 5.1 | 6.1', score => {
    pattern.forEach((mark, i) => { staves(score)[0].bars[i].simileMark = mark })
  })
  editor.edit((tree, score) => {
    const { measure } = gpPlace(tree, score, at(0), 'bar')
    // Adjacent bars share the same voice slots. Empty this bar without
    // creating extra voices that the next bar cannot continue.
    tree.setLinks(measure, 'Voices', refs(measure, 'Voices').map(() => '-1'))
  })
  const original = staves(editor.current.score)[0].bars
  expect(original[0].isEmpty).toBe(true)
  expect(original[0].voices).toHaveLength(original[1].voices.length)
  const { signs, plain, saved } = exportBoth(editor, false)
  expect(signs).toEqual([
    ['P1', 3, 1, 'start', '2', '2'],
    ['P1', 5, 1, 'stop', '', null], ['P1', 5, 1, 'start', '1', '1'],
    ['P1', 6, 1, 'stop', '', null], ['P1', 6, 1, 'start', '2', '2'],
  ])
  const frets = score => staves(score)[0].bars.map(bar => {
    const first = bar.voices[0].beats[0]
    return first.isFullBarRest ? 'rest' : first.notes[0].fret
  })
  expect(frets(plain)).toEqual(['rest', 1, 'rest', 1, 1, 1, 1])
  const second = exportBoth(saved, true)
  expect(marks(staves(second.score)[0])).toEqual(pattern)
  expect(frets(second.plain)).toEqual(frets(plain))
  expect(staves(editor.current.score)[0].bars[6].voices[0].beats[0].notes[0].fret).toBe(6)
})

it('describes only sounding percussion instruments and repeats the original drum', () => {
  const editor = fixture(String.raw`\instrument percussion :1 38 | 42`, score => {
    staves(score)[0].bars[1].simileMark = Simple
  })
  const pitches = score => staves(score)[0].bars.map(bar => drumKey(bar.voices[0].beats[0].notes[0]))
  const [played, hidden] = pitches(editor.current.score)
  expect(played).not.toBe(hidden)
  const xml = exportMusicXml(editor.current.score, { engine, zip, compressed: false })
  const doc = new DOMParser().parseFromString(zip.strFromU8(xml), 'application/xml')
  expect([...doc.querySelectorAll('midi-unpitched')].map(node => Number(node.textContent) - 1)).toEqual([played])
  doc.querySelector('measure-style').remove()
  expect(pitches(read(zip.strToU8(new XMLSerializer().serializeToString(doc))))).toEqual([played, played])
})

it.each([false, true])('applies a left-hand repeat independently of the right-hand piano part (MXL %s)', compressed => {
  const editor = fixture(String.raw`\track "Piano" \staff{score} \tuning piano \instrument acousticgrandpiano
    :1 c4 | d4 | e4 | f4 | g4
    \track "Left" \staff{score} \tuning piano \instrument acousticgrandpiano
    :2 (c3 g3) r | :1 d3 | r | r | c3`, score => {
    const lower = score.tracks.pop().staves[0]
    score.tracks[0].addStaff(lower)
    for (const bar of lower.bars) bar.clef = engine.model.Clef.F4
    lower.bars[2].simileMark = FirstOfDouble
    lower.bars[3].simileMark = SecondOfDouble
  })
  const { signs, score, plain, saved, literal } = exportBoth(editor, compressed)
  expect(signs).toEqual([['P1', 3, 2, 'start', '2', '2'], ['P1', 5, 2, 'stop', '', null]])
  const [upper, lower] = staves(score)
  expect(marks(upper)).toEqual(Array(5).fill(None))
  expect(marks(lower)).toEqual([None, None, FirstOfDouble, SecondOfDouble, None])
  const pitches = bar => bar.voices[0].beats[0].notes.map(n => n.realValue)
  const [right, left] = staves(plain)
  expect(pitches(right.bars[2])).not.toEqual(pitches(right.bars[0]))
  expect(pitches(left.bars[2])).toHaveLength(2)
  expect(pitches(left.bars[2])).toEqual(pitches(left.bars[0]))
  expect(pitches(left.bars[3])).toEqual(pitches(left.bars[1]))
  expect(heard(saved)).toEqual(heard(editor))
  expect(heard(literal)).toEqual(heard(editor))
})

it.each([
  [[Simple], 1], [[None, FirstOfDouble, SecondOfDouble], 2],
  [[None, None, FirstOfDouble], 3], [[None, None, SecondOfDouble], 3],
  [[None, None, FirstOfDouble, Simple], 3],
])('rejects broken references %o before changing the original', (pattern, index) => {
  const archive = fixture(':1 0.1 | 1.1 | r | r', score => {
    pattern.forEach((mark, i) => { staves(score)[0].bars[i].simileMark = mark })
  })
  const source = archive.current, bytes = source.bytes.slice()
  for (const compressed of [false, true])
    expect(() => exportMusicXml(source.score, { engine, zip, compressed })).toThrow(new RegExp(index + '마디'))
  expect(archive.current.bytes).toEqual(bytes)
  expect(archive.canUndo).toBe(false)
})

it('refuses to change a repeat source by slipping another bar in front of the sign', () => {
  const editor = repeatedGuitar()
  const before = editor.current
  for (const [index, action] of [[0, 'insert'], [1, 'insert'], [1, 'remove'], [0, 'remove']]) {
    expect(() => editor.edit(editMeasure(index, action))).toThrow(/반복/)
    expect(editor.current).toBe(before)
    expect(editor.canUndo).toBe(false)
  }
  editor.edit(editMeasure(2, 'insert'))
  expect(marks(staves(editor.current.score)[0])).toEqual([None, Simple, Simple, None, None])
  editor.undo()
  expect(editor.current.bytes).toEqual(before.bytes)
})

it('never edits an invisible GP note, rhythm or voice under a repeat sign', () => {
  const editor = fixture(':1 1.1 | 2.1', score => { staves(score)[0].bars[1].simileMark = Simple })
  const before = editor.current
  const pos = at(1)
  for (const edit of [editPitch(pos, 'move', { string: 1, fret: 5 }), editBeat(pos, 'rest'),
    editBeat(pos, 'duplicate'), editBeat(pos, 'rhythm', { duration: 'Half', dots: 0, numerator: 1, denominator: 1 })]) {
    expect(() => editor.edit(edit)).toThrow(/반복/)
    expect(editor.current).toBe(before)
  }
  expect(editor.canUndo).toBe(false)
  expect(staves(editor.current.score)[0].bars[1].voices[0].beats[0].notes[0].fret).toBe(2)
})

it('allows equal-length meter changes but refuses an incompatible repeated measure', () => {
  const editor = repeatedGuitar()
  for (const bar of [1, 2]) editor.edit(setMeasure(at(bar), { numerator: 8, denominator: 8 }))
  const { plain } = exportBoth(editor, false)
  expect(plain.masterBars[1]).toMatchObject({ timeSignatureNumerator: 8, timeSignatureDenominator: 8 })
  const before = editor.current
  expect(() => editor.edit(setMeasure(at(2), { numerator: 7 }))).toThrow(/3마디.*길이/)
  expect(() => editor.edit(setMeasure(at(0), { numerator: 3 }))).toThrow(/2마디.*길이/)
  expect(editor.current).toBe(before)
  // A foreign file can still arrive with mismatched bars. Test the
  // exporter against that input independently of the editor's guard.
  const foreign = read(before.bytes)
  foreign.masterBars[2].timeSignatureNumerator = 7
  expect(() => exportMusicXml(foreign, { engine, zip, compressed: true })).toThrow(/3마디.*길이/)
  editor.undo()
  expect(editor.current.score.masterBars[2].timeSignatureNumerator).toBe(4)
  editor.redo()
  expect(editor.current.score.masterBars[2].timeSignatureNumerator).toBe(8)
})

it('rejects a damaged chord under an intact repeat symbol in the final MXL entry', () => {
  const editor = repeatedGuitar(), source = editor.current
  const damaged = {
    ...zip,
    zipSync(files) {
      const xml = new DOMParser().parseFromString(zip.strFromU8(files['score.musicxml']), 'application/xml')
      const copy = xml.querySelector('measure[number="2"]')
      copy.querySelector('chord').parentElement.remove()
      const changed = zip.strToU8(new XMLSerializer().serializeToString(xml))
      return zip.zipSync({ ...files, 'score.musicxml': changed })
    },
  }
  expect(() => exportMusicXml(source.score, { engine, zip: damaged, compressed: true })).toThrow(/2마디.*음표/)
  expect(editor.current).toBe(source)
  expect(editor.canUndo).toBe(false)
})

it('rejects a short pickup and an overflowing source instead of stretching or dropping beats', () => {
  for (const [text, pickup] of [[':4 0.1 | :1 r', true], [':1 0.1 0.1 | :1 r', false]]) {
    const editor = fixture(text, score => {
      score.masterBars[0].isAnacrusis = pickup
      staves(score)[0].bars[1].simileMark = Simple
    })
    expect(() => exportMusicXml(editor.current.score, { engine, zip, compressed: false })).toThrow(/2마디.*길이/)
    expect(editor.canUndo).toBe(false)
  }
})
