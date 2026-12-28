// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { expressionPath } from '../../../../tools/alphatex/score-expression.mjs'
import { mixPath } from '../../../../tools/alphatex/score-mix.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { editMix } from '../../../../tools/alphatex/studio-web/gp-mix-edit.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { scalePath } from '../../../../tools/alphatex/studio-web/gp-scale-data.mjs'
import { inputPath } from '../../../../tools/alphatex/studio-web/gp-staff-input.mjs'
import { patchStyle } from '../../../../tools/alphatex/studio-web/gp-style-binary.mjs'
import { checkedStyle, notationStyle, setStyle } from '../../../../tools/alphatex/studio-web/gp-stylesheet.mjs'
import { stylesheetPanel } from '../../../../tools/alphatex/studio-web/gp-stylesheet-panel.mjs'
import { gpPlace, property } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { notationBits, stylePath } from '../../../../tools/alphatex/studio-web/gp-track-views.mjs'

const gpif = 'Content/score.gpif'
const pos = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const guitar = '\\track "Strings" \\instrument 25 :4 0.1 r r r'
const both = '\\track "Keys" \\staff {score} \\tuning piano \\instrument 0 :4 c4 r r r ' + guitar
const open = source => openGpArchive(source, { engine, zip })
const read = bytes => engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
const pack = files => zip.zipSync(files, { level: 0 })
const filesOf = archive => zip.unzipSync(archive.current.bytes)
const apply = (archive, settings) => archive.edit(setStyle({ ...notationStyle(archive.current.score), ...settings }))

// Encode independent GP records, including keys the editor cannot generate.
function int32(value) {
  const bytes = new Uint8Array(4)
  new DataView(bytes.buffer).setInt32(0, value)
  return Array.from(bytes)
}

function record(path, type, bytes) {
  const key = zip.strToU8(path)
  return [key.length, ...key, type, ...bytes]
}

function binary(entries, tail = []) {
  return Uint8Array.from([...int32(entries.length), ...entries.flat(), ...tail])
}

function checkStyle(bytes, expected) {
  const { barNumber, ...properties } = expected
  const score = read(bytes)
  expect(score.stylesheet).toMatchObject(properties)
  for (const name of ['scoreConfig', 'tabConfig', 'slashConfig', 'numberedConfig'])
    expect(score.stylesheet[name].barNumber).toBe(barNumber)
  expect(notationStyle(open(bytes).current.score)).toEqual(expected)
}

it('loads just the style, rejects a malformed or late file and edits the archive only on Apply', async () => {
  const archive = open(guitar)
  const initial = archive.current, original = notationStyle(initial.score)
  const proposed = { ...original, hideDynamics: !original.hideDynamics }
  const style = stylesheetPanel({ current: () => archive.current, commit: () => true,
    applyStyle(change) { archive.edit(change); return true } })
  const panel = style.draw()
  expect(style.pending()).toBe(false)
  const ui = key => panel.querySelector('[data-gp-style="' + key + '"]')
  const load = async (text, size = 256) => {
    const file = ui('file')
    Object.defineProperty(file, 'files', { configurable: true, value: [{ text, size }] })
    await file.onchange()
  }
  for (const value of ['[', JSON.stringify({ ...proposed, title: 'No' }),
    JSON.stringify({ ...proposed, hideDynamics: 1 })]) {
    await load(async () => value)
    expect(ui('status').classList.contains('is-error')).toBe(true)
    expect(style.pending()).toBe(false)
    expect(ui('apply').disabled).toBe(true)
    expect(archive.current).toBe(initial)
  }
  let read = false
  await load(() => { read = true }, 65537)
  expect(read).toBe(false)
  const late = Promise.withResolvers()
  const first = load(() => late.promise)
  expect(style.pending()).toBe(true)
  await load(async () => JSON.stringify(proposed))
  late.resolve(JSON.stringify(original))
  await first
  expect(ui('hideDynamics').checked).toBe(proposed.hideDynamics)
  expect(style.pending()).toBe(true)
  expect(archive.canUndo).toBe(false)
  ui('apply').click()
  expect(style.pending()).toBe(false)
  expect(notationStyle(archive.current.score)).toEqual(proposed)
  archive.undo()
  expect(archive.canUndo).toBe(false)
  style.draw()
  const moved = Promise.withResolvers()
  const pending = load(() => moved.promise)
  archive.redo()
  style.draw()
  moved.resolve(JSON.stringify(original))
  await pending
  expect(style.pending()).toBe(false)
  expect(ui('status').classList.contains('is-error')).toBe(true)
  expect(ui('apply').disabled).toBe(true)
  expect(ui('hideDynamics').checked).toBe(proposed.hideDynamics)
  expect(notationStyle(archive.current.score)).toEqual(proposed)
  const abandoned = Promise.withResolvers()
  const opening = load(() => abandoned.promise)
  expect(style.pending()).toBe(true)
  style.destroy()
  abandoned.resolve(JSON.stringify(original))
  await opening
  expect(style.pending()).toBe(false)
  expect(ui('hideDynamics').checked).toBe(proposed.hideDynamics)
})

it('creates a missing stylesheet and reopens every setting in alphaTab for both part and score', () => {
  const files = filesOf(open(both))
  delete files[stylePath]
  const source = pack(files), editor = open(source)
  const initial = notationStyle(editor.current.score)
  const settings = {
    barNumber: 2, singleTrackTrackNamePolicy: 0, multiTrackTrackNamePolicy: 2,
    firstSystemTrackNameMode: 0, otherSystemsTrackNameMode: 0,
    firstSystemTrackNameOrientation: 0, otherSystemsTrackNameOrientation: 0,
    bracketExtendMode: 2, extendBarLines: true, useSystemSignSeparator: true,
    hideDynamics: true, globalDisplayTuning: false, tuningDisplayMode: 1,
    globalDisplayChordDiagramsOnTop: false, globalDisplayChordDiagramsInScore: true,
  }
  editor.edit(setStyle(settings))
  const first = editor.current
  checkStyle(first.bytes, settings)
  editor.saved(first.id)
  editor.undo()
  expect(editor.canUndo).toBe(false)
  expect(editor.dirty).toBe(true)
  expect(editor.current.bytes).toBe(source)
  expect(filesOf(editor)[stylePath]).toBeUndefined()
  editor.redo()
  expect(editor.dirty).toBe(false)
  expect(editor.current.bytes).toEqual(first.bytes)
  const swap = { ...initial, barNumber: 0, singleTrackTrackNamePolicy: 2, multiTrackTrackNamePolicy: 0 }
  editor.edit(setStyle(swap))
  checkStyle(editor.current.bytes, swap)
  editor.edit(setStyle(initial))
  checkStyle(editor.current.bytes, initial)
  checkStyle(first.bytes, settings)
  expect(notationStyle(first.score)).toEqual(settings)
})

it('retains every unrelated record and the opaque suffix when updating and appending in the same edit', () => {
  const files = filesOf(open(guitar))
  const template = '악보 %title%', text = zip.strToU8(template)
  const entries = [
    record('Header/Title', 3, [0, text.length, ...text]),
    record('System/trackNameModeSingle', 1, int32(1)),
    record('Other/Float', 2, [63, 128, 0, 0]),
    record('Other/Point', 4, [...int32(-1), ...int32(9)]),
    record('Other/Size', 5, [...int32(800), ...int32(600)]),
    record('Other/Rect', 6, [1, 2, 3, 4].flatMap(int32)),
    record('Other/Colour', 7, [33, 0, 96, 255]),
  ]
  const hide = value => record('StandardNotation/hideDynamics', 0, [value])
  const tail = [10, 255, 0]
  files[stylePath] = binary([hide(0), ...entries], tail)
  const editor = open(pack(files))
  const original = editor.current.views[stylePath]
  apply(editor, { hideDynamics: true, tuningDisplayMode: 1 })
  expect(filesOf(editor)[stylePath]).toEqual(binary([hide(1), ...entries,
    record('Global/TuningDisplayMode', 1, int32(0))], tail))
  expect(read(editor.current.bytes).style.headerAndFooter.get(0).template).toBe(template)
  expect(original).toEqual(files[stylePath])
  editor.undo()
  expect(filesOf(editor)[stylePath]).toEqual(files[stylePath])
})

function mixedFile(tagged) {
  const archive = open(both), files = filesOf(archive)
  const xml = tagged ? zip.strFromU8(files[gpif]) : new XMLSerializer().serializeToString(archive.current.tree.doc)
  files[gpif] = zip.strToU8(xml.replace('</GPIF>', '\r\n<OtherData><![CDATA[A & B]]></OtherData>\r\n</GPIF>'))
  if (tagged) files[inputPath] = zip.strToU8('[[0, 0]]\n')
  else delete files[inputPath]
  files[mixPath] = zip.strToU8('[{"bar":0,"track":1,"kind":"volume","position":0.5,"value":64,"linear":false}]\n')
  files[scalePath] = zip.strToU8('[ ]\n')
  files[expressionPath] = zip.strToU8('{ "drums": [], "notes": [] }\n')
  files['Content/Assets/Unknown'] = Uint8Array.of(0, 255, 80, 90)
  return pack(files)
}

function sameExceptStyle(old, next) {
  const before = zip.unzipSync(old), after = zip.unzipSync(next)
  expect(after[stylePath]).not.toEqual(before[stylePath])
  delete before[stylePath]
  delete after[stylePath]
  expect(after).toEqual(before)
}

it.each([true, false])('keeps original mixed-staff XML and attachments with Studio input addresses = %s', tagged => {
  const source = mixedFile(tagged), untouched = source.slice()
  const editor = open(source), heard = editor.performance().bytes
  apply(editor, { hideDynamics: true })
  const first = editor.current.bytes.slice()
  sameExceptStyle(untouched, first)
  const reopened = open(first)
  expect(reopened.performance().bytes).toEqual(heard)
  const { score, tree } = reopened.current
  expect(tree.root.querySelector('OtherData').textContent).toBe('A & B')
  expect(noteAt(score, pos)).toMatchObject({ isPiano: true, realValue: 60 })
  expect(noteAt(score, { ...pos, track: 1 })).toMatchObject({ isStringed: true, string: 6, fret: 0, realValue: 64 })
  expect(noteAt(read(first), pos).isStringed).toBe(tagged)
  expect(property(gpPlace(tree, score, pos).head, 'String')).toBeUndefined()
  editor.edit(editPitch(pos, 'move', { midi: 62 }))
  const edited = editor.current.bytes.slice()
  expect(noteAt(read(edited), pos)).toMatchObject({ isStringed: true, realValue: 62 })
  expect(noteAt(open(edited).current.score, pos)).toMatchObject({ isPiano: true, realValue: 62 })
  apply(editor, { hideDynamics: false })
  const last = editor.current.bytes.slice()
  sameExceptStyle(edited, last)
  editor.undo()
  expect(editor.current.bytes).toEqual(edited)
  editor.undo()
  expect(editor.current.bytes).toEqual(first)
  expect(editor.performance().bytes).toEqual(heard)
  editor.redo()
  editor.redo()
  expect(editor.current.bytes).toEqual(last)
  expect(noteAt(editor.current.score, pos)).toMatchObject({ isPiano: true, realValue: 62 })
  expect(source).toEqual(untouched)
})

it('stores a changed mix between style edits and restores the original JSON with undo', () => {
  const editor = open(mixedFile(true)), saved = filesOf(editor)
  apply(editor, { hideDynamics: true })
  const [point] = editor.current.mix
  editor.edit(editMix(point, { ...point, value: 59 }))
  const mixed = editor.current.bytes.slice()
  apply(editor, { hideDynamics: false })
  sameExceptStyle(mixed, editor.current.bytes)
  expect(open(editor.current.bytes).current.mix).toEqual([{ ...point, value: 59 }])
  editor.undo()
  editor.undo()
  expect(filesOf(editor)[mixPath]).toEqual(saved[mixPath])
  editor.redo()
  expect(editor.current.bytes).toEqual(mixed)
})

it('rejects competing style paths without blocking part notation or overwriting either file', () => {
  const files = filesOf(open(guitar))
  files['Alternate/BinaryStylesheet'] = files[stylePath].slice()
  const editor = open(pack(files))
  editor.edit(setTrack(pos, { notation: notationBits.standard }))
  const saved = editor.current
  expect(saved.score.tracks[0].staves[0].showTablature).toBe(false)
  expect(() => apply(editor, { hideDynamics: true })).toThrow(/구별/)
  expect(editor.current).toBe(saved)
  const copy = filesOf(editor)
  for (const key of [stylePath, 'Alternate/BinaryStylesheet', gpif]) expect(copy[key]).toEqual(files[key])
  editor.undo()
  expect(editor.canUndo).toBe(false)
  editor.redo()
  expect(() => apply(editor, { hideDynamics: true })).toThrow(/구별/)
  expect(editor.current.bytes).toEqual(saved.bytes)
})

it('checks the stored type even when the renderer accepts the apparent value of an unchanged setting', () => {
  const files = filesOf(open(guitar))
  files[stylePath] = binary([record('System/barIndexDrawType', 2, int32(0))])
  const source = pack(files), editor = open(source)
  expect(notationStyle(editor.current.score).barNumber).toBe(0)
  expect(() => apply(editor, { hideDynamics: true })).toThrow(/스타일/)
  expect(editor.current.bytes).toBe(source)
  expect(editor.canUndo).toBe(false)
})

it('refuses unsupported choices, inconsistent staff settings and files carrying unrelated score data', () => {
  const { score } = open(guitar).current
  const style = notationStyle(score)
  expect(checkedStyle(JSON.parse(JSON.stringify(style)))).toEqual(style)
  const { barNumber, ...incomplete } = style
  for (const invalid of [null, [], incomplete, { ...incomplete, title: 'Other' }, { ...style, lyrics: '' },
    { ...style, barNumber: 3 }, { ...style, tuningDisplayMode: '1' }, { ...style, hideDynamics: 1 },
    { ...style, bracketExtendMode: -1 }, { ...style, firstSystemTrackNameMode: 0.5 }])
    expect(() => setStyle(invalid)).toThrow()
  score.stylesheet.slashConfig.barNumber = (barNumber + 1) % 3
  expect(() => notationStyle(score)).toThrow(/마디 번호/)
})

it('leaves the redo branch intact after an invalid source record, no change or a failed readback', () => {
  const editor = open(guitar)
  apply(editor, { hideDynamics: true })
  const success = editor.current.bytes.slice()
  editor.undo()
  const prior = editor.current, style = notationStyle(prior.score)
  expect(() => apply(editor, {})).toThrow(/바뀐/)
  const change = setStyle({ ...style, hideDynamics: true })
  // Simulate corrupt stored records on the private edit branch. The GP
  // importer itself is permissive about flags, enum values and duplicates.
  const setting = record('Global/DisplayTuning', 0, [1])
  const bad = [
    binary([setting, setting]), binary([record('Other', 8, [])]),
    binary([record('Header/Title', 3, [0, 8, 1])]), binary([record('Header/Title', 3, [255, 255])]),
    binary([record('System/trackNameModeMulti', 1, [0, 0])]),
    binary([record('System/barIndexDrawType', 2, int32(0))]),
    binary([record('System/barIndexDrawType', 1, int32(9))]),
    binary([record('Global/TuningDisplayMode', 1, int32(1))]),
    binary([record('System/showTrackNameSingle', 0, [2])]),
    binary([record('StandardNotation/hideDynamics', 1, int32(0))]),
    binary([record('', 0, [0])]), binary([[1, 255, 0, 1]]),
    Uint8Array.from(int32(-1)), Uint8Array.of(0, 0),
  ]
  for (const bytes of bad) {
    const copy = bytes.slice()
    expect(() => editor.edit((tree, score, views) => {
      views[stylePath] = bytes
      return change(tree, score, views)
    })).toThrow(/스타일/)
    expect(bytes).toEqual(copy)
  }
  expect(() => editor.edit((tree, score, views) => {
    const original = views[stylePath]
    const check = change(tree, score, views)
    views[stylePath] = original
    return check
  })).toThrow(/다시 연/)
  expect(editor.current).toBe(prior)
  expect(editor.canUndo).toBe(false)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(editor.current.bytes).toEqual(success)
})

it('refuses values and byte lengths that cannot be represented by the GP binary fields', () => {
  for (const [key, value] of [['', 0], ['가'.repeat(86), true], ['A', 0.5], ['A', 2 ** 31], ['A', '0']])
    expect(() => patchStyle(undefined, new Map([[key, value]]))).toThrow(/스타일/)
  const source = binary([record('A', 0, [1])])
  expect(() => patchStyle(source, new Map([['A', 1]]))).toThrow(/스타일/)
  const view = Uint8Array.of(1, ...source, 9).subarray(1, 1 + source.length)
  expect(patchStyle(view, new Map([['A', false]]))).toEqual(binary([record('A', 0, [0])]))
  expect(view).toEqual(source)
})
