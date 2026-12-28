// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { planSystems, readSystems } from '../../../../tools/alphatex/studio-web/gp-design-systems.mjs'
import { gpPrintLayout } from '../../../../tools/alphatex/studio-web/gp-print-layout.mjs'
import { moveTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { append, field, gpTree, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const open = source => openGpArchive(source, { engine, zip })
const saved = editor => open(editor.current.bytes)
const read = ({ current: { tree, score } }, part) => readSystems(tree, score, part)
const plan = ({ current: { tree, score } }, part, command) => planSystems(tree, score, part, command).change
const place = (editor, part, command) => editor.edit(plan(editor, part, command))
const music = editor => midiSourcePattern(importMidiSource(editor.performance().bytes))
  .notes.map(n => [n.track, n.pitch, n.start, n.duration])
const track = (tree, part) => tree.row('Tracks', tree.order[part])

function fixture(double = false) {
  const input = new engine.importer.AlphaTexImporter()
  const bars = (note, rests = []) => Array.from({ length: 10 }, (_, i) =>
    ':1 ' + (rests.includes(i) ? 'r' : note)).join(' | ')
  input.initFromString('\\track "First" \\instrument 25 ' + bars('0.1') +
    ' \\track "Second" \\instrument 26 ' + bars('0.3') +
    (double ? ' \\track "Lower" \\instrument 25 ' + bars('0.6', [3, 4]) : ''), new engine.Settings())
  const score = input.readScore()
  score.defaultSystemsLayout = 4
  score.systemsLayout = [2, 3]
  score.tracks[0].defaultSystemsLayout = 3
  score.tracks[0].systemsLayout = [4, 2]
  score.tracks[1].defaultSystemsLayout = 2
  score.tracks[1].systemsLayout = [3, 5, 5]
  if (double) {
    const lower = score.tracks.pop().staves[0]
    score.tracks[0].addStaff(lower)
    lower.bars[3].simileMark = engine.model.SimileMark.FirstOfDouble
    lower.bars[4].simileMark = engine.model.SimileMark.SecondOfDouble
  }
  return open(new engine.exporter.Gp7Exporter().export(score))
}

function displayed(score, tracks) {
  const settings = new engine.Settings()
  Object.assign(settings.core, { engine: 'svg', useWorkers: false, enableLazyLoading: false })
  settings.display.systemsLayoutMode = engine.SystemsLayoutMode.UseModelLayout
  const renderer = new engine.rendering.ScoreRenderer(settings)
  renderer.width = 900
  let failure
  renderer.error.on(error => { failure = error })
  try {
    renderer.renderScore(score, tracks)
    if (failure) throw failure
    return renderer.boundsLookup.staffSystems.map(system => system.bars.length)
  } finally { renderer.destroy() }
}

function printed(score, tracks, first = 1) {
  const options = { tracks, first, last: score.masterBars.length, profile: 'source', title: 'Study',
    layout: 'source', paper: 'A4', orientation: 'portrait', staff: 7, margin: 12 }
  return gpPrintLayout(engine, score, options).pages.flat().map(row => row.last - row.first + 1)
}

it('extends or clips the saved system counts at the written end and keeps each part independent', () => {
  const editor = fixture()
  expect(read(editor, null)).toEqual({ size: 4, counts: [2, 3, 4, 1] })
  expect(read(editor, 0)).toEqual({ size: 3, counts: [4, 2, 3, 1] })
  expect(read(editor, 1)).toEqual({ size: 2, counts: [3, 5, 2] })
  const original = editor.current, before = original.bytes.slice(), notes = music(editor)
  const choice = { kind: 'layout', counts: [1, 2, 3, 4] }
  const apply = plan(editor, 0, choice)
  choice.counts[0] = 8
  choice.kind = 'default'
  editor.edit(apply)
  place(editor, null, { kind: 'default', size: 3 })
  const copy = saved(editor), { tree, score } = copy.current
  expect(read(copy, 0)).toEqual({ size: 3, counts: [1, 2, 3, 4] })
  expect(read(copy, null)).toEqual({ size: 3, counts: [3, 3, 3, 1] })
  expect(read(copy, 1)).toEqual(read({ current: original }, 1))
  expect(score.systemsLayout).toEqual([])
  expect(score.tracks[1].systemsLayout).toEqual([3, 5, 5])
  expect(textOf(one(tree.root, 'Score'), 'ScoreSystemsDefaultLayout')).toBe('3')
  expect(textOf(track(tree, 0), 'SystemsLayout')).toBe('1 2 3 4')
  for (const [part, tracks] of [[null, [0, 1]], [0, [0]], [1, [1]]]) {
    expect(displayed(score, tracks)).toEqual(read(copy, part).counts)
    expect(printed(score, tracks)).toEqual(read(copy, part).counts)
  }
  expect(printed(score, [0], 3)).toEqual([1, 3, 4])
  expect(music(copy)).toEqual(notes)
  expect(original.bytes).toEqual(before)
  const prior = zip.unzipSync(before), after = zip.unzipSync(copy.current.bytes)
  for (const [name, bytes] of Object.entries(prior)) if (!name.endsWith('.gpif')) expect(after[name]).toEqual(bytes)
  editor.undo()
  expect(read(editor, null).counts).toEqual([2, 3, 4, 1])
  expect(read(editor, 0).counts).toEqual([1, 2, 3, 4])
  editor.undo()
  expect(editor.current.bytes).toEqual(before)
  editor.redo()
  editor.redo()
  expect(read(editor, null)).toEqual(read(copy, null))
  expect(read(editor, 0)).toEqual(read(copy, 0))
  expect(music(editor)).toEqual(notes)
})

it('uses the reader defaults when fields are absent, then writes the GPIF part spelling and clears overrides', () => {
  const editor = fixture()
  editor.edit(tree => {
    const item = track(tree, 1)
    one(item, 'SystemsDefautLayout').remove()
    one(item, 'SystemsLayout').remove()
    append(item, 'CustomLayout', 'leave this alone')
  })
  const fallback = editor.current.score.tracks[1].defaultSystemsLayout
  expect(read(editor, 1)).toEqual({ size: fallback, counts: [3, 3, 3, 1] })
  place(editor, 1, { kind: 'layout', counts: [5, 5] })
  place(editor, 1, { kind: 'default', size: 4 })
  const copy = saved(editor), item = track(copy.current.tree, 1)
  expect(textOf(item, 'SystemsDefautLayout')).toBe('4')
  expect(one(item, 'SystemsDefaultLayout')).toBeUndefined()
  expect(textOf(item, 'CustomLayout')).toBe('leave this alone')
  expect(copy.current.score.tracks[1].systemsLayout).toEqual([])
  expect(read(copy, 1)).toEqual({ size: 4, counts: [4, 4, 2] })
  expect(read(copy, null).counts).toEqual([2, 3, 4, 1])
})

it('moves bars by the selected system, removing an exhausted neighbor and creating a new last row', () => {
  const editor = fixture()
  const shift = (kind, bar, expected) => {
    place(editor, 0, { kind, bar })
    expect(read(editor, 0).counts).toEqual(expected)
  }
  shift('more', 1, [5, 1, 3, 1])
  shift('more', 4, [6, 3, 1])
  shift('less', 6, [6, 2, 2])
  shift('break', 0, [1, 5, 2, 2])
  shift('join', 0, [6, 2, 2])
  shift('less', 9, [6, 2, 1, 1])
  shift('join', 6, [6, 3, 1])
  expect(displayed(saved(editor).current.score, [0])).toEqual([6, 3, 1])
  expect(read(editor, null).counts).toEqual([2, 3, 4, 1])
})

it('protects a double simile on the lower staff but keeps the other part independently editable', () => {
  const editor = fixture(true)
  const before = editor.current
  expect(read(editor, 0).counts).toEqual([3, 2, 3, 2])
  expect(displayed(before.score, [0])).toEqual(read(editor, 0).counts)
  for (const part of [0, null]) {
    for (const command of [{ kind: 'default', size: 4 }, { kind: 'layout', counts: [4, 6] }, { kind: 'break', bar: 3 }])
      expect(() => place(editor, part, command)).toThrow(/두 마디 반복/)
  }
  expect(() => place(editor, 0, { kind: 'more', bar: 0 })).toThrow(/두 마디 반복/)
  expect(() => place(editor, 0, { kind: 'less', bar: 3 })).toThrow(/두 마디 반복/)
  expect(editor.current).toBe(before)
  expect(editor.dirty).toBe(false)
  place(editor, 1, { kind: 'layout', counts: [4, 6] })
  place(editor, 0, { kind: 'join', bar: 0 })
  const copy = saved(editor)
  expect(displayed(copy.current.score, [1])).toEqual([4, 6])
  expect(displayed(copy.current.score, [0])).toEqual([5, 3, 2])
  expect(printed(copy.current.score, [0])).toEqual([5, 3, 2])
})

it('edits the chosen part after a track reorder and rejects a plan made at its former position', () => {
  const editor = fixture(), first = read(editor, 0), second = read(editor, 1)
  const stale = plan(editor, 1, { kind: 'default', size: 5 })
  editor.edit(moveTrack({ track: 1 }, 0))
  expect(() => editor.edit(stale)).toThrow(/악보가 바뀌었습니다/)
  expect(read(editor, 0)).toEqual(second)
  expect(read(editor, 1)).toEqual(first)
  place(editor, 0, { kind: 'default', size: 5 })
  const copy = saved(editor)
  expect(read(copy, 0)).toEqual({ size: 5, counts: [5, 5] })
  expect(read(copy, 1)).toEqual(first)
  expect(read(copy, null).counts).toEqual([2, 3, 4, 1])
  expect(() => place(copy, 0, { kind: 'default', size: 5 })).toThrow(/이미 같은 단 구성/)
  expect(copy.canUndo).toBe(false)
})

it('rejects empty systems, invalid ranges and stale layouts without changing the revision or redo', () => {
  const editor = fixture()
  const change = plan(editor, null, { kind: 'default', size: 7 })
  place(editor, 0, { kind: 'break', bar: 0 })
  editor.undo()
  const original = editor.current
  expect(() => editor.edit(change)).toThrow(/바뀌었습니다/)
  const sparse = new Array(2)
  sparse[0] = 10
  for (const command of [
    ...[0, -1, 0.5, Infinity, '3', Number.MAX_SAFE_INTEGER + 1].map(size => ({ kind: 'default', size })),
    ...[[], [1, 0, 9], [1, 2], [6, 5], [4.5, 5.5], [5, '5'], sparse, null].map(counts => ({ kind: 'layout', counts })),
    { kind: 'more', bar: -1 }, { kind: 'break', bar: 10 }, { kind: 'break', bar: 3 },
    { kind: 'less', bar: 9 }, { kind: 'join', bar: 9 }, { kind: 'more', bar: 9 },
    { kind: 'other', bar: 0 }, null,
  ]) expect(() => place(editor, 0, command)).toThrow()
  for (const part of [-1, 2, undefined, '0']) expect(() => read(editor, part)).toThrow()
  expect(editor.current).toBe(original)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(read(editor, 0).counts).toEqual([1, 3, 2, 3, 1])
})

it('refuses malformed GPIF even when the importer would coerce it to a valid layout', () => {
  const { current: { score, tree } } = fixture()
  for (const corrupt of [
    item => append(item, 'SystemsLayout', '4 2'),
    item => append(item, 'SystemsDefautLayout', '3'),
    item => field(item, 'SystemsDefautLayout', '3.5'),
    item => field(item, 'SystemsDefautLayout', '0'),
    item => field(item, 'SystemsLayout', '4x 2'),
    item => field(item, 'SystemsLayout', '4 0 2'),
    item => field(item, 'SystemsLayout', '4 3'),
    item => append(one(item, 'SystemsLayout'), 'Unknown', ''),
    item => item.remove(),
  ]) {
    const draft = gpTree(tree.doc.cloneNode(true))
    corrupt(track(draft, 0))
    expect(() => readSystems(draft, score, 0)).toThrow()
    expect(() => planSystems(draft, score, 0, { kind: 'default', size: 4 })).toThrow()
  }
  const draft = gpTree(tree.doc.cloneNode(true))
  append(one(draft.root, 'Score'), 'ScoreSystemsLayout', '2 3')
  expect(() => readSystems(draft, score, null)).toThrow()
})

it('checks the reopened part, ensemble and neighboring widths before committing', () => {
  const editor = fixture()
  const before = editor.current
  const change = plan(editor, 0, { kind: 'layout', counts: [1, 9] })
  expect(() => editor.edit((draft, source) => {
    field(track(draft, 0), 'SystemsLayout', '3 7')
    return change(draft, source)
  })).toThrow(/단 구성이 바뀌었습니다/)
  expect(editor.current).toBe(before)
  for (const alter of [
    tree => field(track(tree, 0), 'SystemsLayout', '1 8'),
    tree => field(track(tree, 1), 'SystemsLayout', '1 9'),
    tree => field(one(tree.root, 'Score'), 'ScoreSystemsLayout', '1 9'),
  ]) {
    expect(() => editor.edit((draft, source) => {
      const check = change(draft, source)
      alter(draft)
      return check
    })).toThrow(/단 구성/)
    expect(editor.current).toBe(before)
  }
  expect(() => editor.edit((draft, source) => {
    const check = change(draft, source)
    return next => {
      next.score.tracks[1].staves[0].bars[0].displayScale = 2
      check(next)
    }
  })).toThrow(/마디 폭/)
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
})
