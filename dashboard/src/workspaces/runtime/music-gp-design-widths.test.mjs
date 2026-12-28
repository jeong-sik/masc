// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { planWidths, readWidths } from '../../../../tools/alphatex/studio-web/gp-design-widths.mjs'
import { append, attr, child, children, field, one, refs, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const open = bytes => openGpArchive(bytes, { engine, zip })
const saved = editor => open(editor.current.bytes)
const widths = ({ current: { tree, score } }, part) => readWidths(tree, score, part)
const plan = ({ current: { tree, score } }, part, ...entries) => planWidths(tree, score, part, entries).change
const heard = editor => midiSourcePattern(importMidiSource(editor.performance().bytes))
  .notes.map(n => [n.track, n.pitch, n.start, n.duration])
const change = (bar, weight) => ({ bar, weight })
const row = (tree, slot, bar = 0) => slot === null ? tree.masters[bar] : tree.at(tree.masters[bar], 'Bars', slot)
const properties = node => children(one(node, 'XProperties'), 'XProperty')
function addWidth(owner, type, value, master = false) {
  const prop = append(child(owner, 'XProperties'), 'XProperty')
  prop.setAttribute('id', master ? '1124073984' : '1124139520')
  field(prop, type, value)
  return prop
}

function ensemble(grand = false) {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "A" \\instrument 25 :1 0.1 | 0.1 | r | r ' +
    '\\track "B" \\instrument 27 :1 0.3 | r | 0.3 | r ' +
    (grand ? '\\track "Lower" \\instrument 25 :1 0.6 | r | r | r' : ''), new engine.Settings())
  const score = input.readScore()
  if (grand) {
    score.tracks[0].addStaff(score.tracks.pop().staves[0])
    score.tracks[1].isVisibleOnMultiTrack = false
  }
  score.systemsLayout = [2, 2]
  score.tracks[0].systemsLayout = [2, 2]
  score.tracks[1].systemsLayout = [1, 3]
  return open(new engine.exporter.Gp7Exporter().export(score))
}

function firstSystem(editor, tracks) {
  const settings = new engine.Settings()
  Object.assign(settings.core, { engine: 'svg', useWorkers: false, enableLazyLoading: false })
  settings.display.systemsLayoutMode = engine.SystemsLayoutMode.UseModelLayout
  const renderer = new engine.rendering.ScoreRenderer(settings)
  renderer.width = 900
  let failure
  renderer.error.on(error => { failure = error })
  try {
    renderer.renderScore(editor.current.score, tracks)
    if (failure) throw failure
    return renderer.boundsLookup.staffSystems[0].bars.map(b => b.realBounds.w)
  } finally { renderer.destroy() }
}

it('resizes adjacent bars on the solo sheet and full score independently across GP saves and undo', () => {
  const editor = ensemble(), original = editor.current.bytes.slice(), notes = heard(editor)
  const solo = firstSystem(editor, [0]), full = firstSystem(editor, [0, 1])
  const entries = [change(0, 1.25), change(1, 0.75)]
  const edit = plan(editor, 0, ...entries)
  entries[0].weight = 4
  editor.edit(edit)
  expect(firstSystem(editor, [0, 1])).toEqual(full)
  editor.edit(plan(editor, null, change(0, 0.5), change(1, 1.5)))
  const copy = saved(editor), a = firstSystem(copy, [0]), b = firstSystem(copy, [0, 1])
  expect(a[0]).toBeGreaterThan(solo[0])
  expect(a[1]).toBeLessThan(solo[1])
  expect(b[0]).toBeLessThan(full[0])
  expect(b[1]).toBeGreaterThan(full[1])
  expect(widths(copy, 0)).toEqual([1.25, 0.75, 1, 1])
  expect(widths(copy, 1)).toEqual([1, 1, 1, 1])
  expect(widths(copy, null)).toEqual([0.5, 1.5, 1, 1])
  expect(copy.current.score.tracks[1].systemsLayout).toEqual([1, 3])
  expect(heard(copy)).toEqual(notes)
  const files = zip.unzipSync(copy.current.bytes)
  for (const [key, bytes] of Object.entries(zip.unzipSync(original)))
    if (key !== 'Content/score.gpif') expect(files[key]).toEqual(bytes)
  editor.undo()
  expect(firstSystem(editor, [0, 1])).toEqual(full)
  expect(firstSystem(editor, [0])).toEqual(a)
  editor.undo()
  expect(editor.current.bytes).toEqual(original)
  editor.redo()
  editor.redo()
  expect(firstSystem(saved(editor), [0, 1])).toEqual(b)
})

it('updates every staff of a grand staff, retaining Float, Double and unrelated properties on reset', () => {
  const editor = ensemble(true)
  editor.edit(tree => {
    for (const [slot, type] of ['Float', 'Double'].entries()) {
      const owner = row(tree, slot)
      addWidth(owner, type, '1.25').setAttribute('source', 'manual')
      const extra = append(child(owner, 'XProperties'), 'XProperty')
      extra.setAttribute('id', '99')
      field(extra, 'Int', 7)
    }
  })
  const notes = heard(editor)
  editor.edit(plan(editor, 1, change(0, 0.75)))
  editor.edit(plan(editor, 0, change(0, 1.75), change(1, 1.5)))
  const before = saved(editor)
  for (const [slot, type] of ['Float', 'Double'].entries()) {
    const owner = row(before.current.tree, slot)
    const width = properties(owner).find(prop => attr(prop, 'id') === '1124139520')
    expect(attr(width, 'source')).toBe('manual')
    expect(Number(textOf(width, type))).toBe(1.75)
    expect(before.current.score.tracks[0].staves[slot].bars[0].displayScale).toBe(1.75)
  }
  editor.edit(plan(editor, 0, change(0, null)))
  const copy = saved(editor)
  expect(widths(copy, 0)).toEqual([1, 1.5, 1, 1])
  expect(widths(copy, 1)[0]).toBe(0.75)
  expect(copy.current.score.tracks[1].isVisibleOnMultiTrack).toBe(false)
  for (const slot of [0, 1]) {
    const props = properties(row(copy.current.tree, slot))
    expect(props.some(prop => attr(prop, 'id') === '1124139520')).toBe(false)
    expect(textOf(props.find(prop => attr(prop, 'id') === '99'), 'Int')).toBe('7')
  }
  expect(heard(copy)).toEqual(notes)
})

it('detaches a shared GPIF bar and its voices without changing the other part', () => {
  const editor = open('\\track "A" \\instrument 25 :1 0.1 \\track "B" \\instrument 25 :1 0.1')
  editor.edit(tree => {
    const [id] = refs(tree.masters[0], 'Bars')
    tree.setLinks(tree.masters[0], 'Bars', [id, id])
  })
  const shared = row(editor.current.tree, 1)
  expect(row(editor.current.tree, 0)).toBe(shared)
  editor.edit(plan(editor, 0, change(0, 1.75)))
  const copy = saved(editor), { tree, score } = copy.current
  expect(attr(row(tree, 1), 'id')).toBe(attr(shared, 'id'))
  expect(row(tree, 0) === row(tree, 1)).toBe(false)
  expect(refs(row(tree, 0), 'Voices')[0]).not.toBe(refs(row(tree, 1), 'Voices')[0])
  for (const [i, track] of score.tracks.entries()) {
    const bar = track.staves[0].bars[0]
    expect(bar.voices[0].bar === bar).toBe(true)
    expect(bar.displayScale).toBe(i ? 1 : 1.75)
    expect(bar.voices[0].beats.map(b => b.notes[0].realValue)).toEqual([64])
  }
})

it('refuses corrupt widths only in the selected part and reports conflicting staves', () => {
  const editor = ensemble(true)
  editor.edit(tree => {
    addWidth(row(tree, 1, 1), 'Double', 2)
    addWidth(row(tree, null), 'Float', 1.25, true)
  })
  const before = editor.current
  expect(() => widths(editor, 0)).toThrow(/2마디/)
  expect(() => plan(editor, null, change(0, 1))).toThrow()
  expect(editor.current).toBe(before)
  editor.edit(plan(editor, 1, change(0, 2)))
  expect(widths(saved(editor), 1)[0]).toBe(2)
  for (const damage of [
    owner => addWidth(owner, 'Double', '1.25x'),
    owner => addWidth(owner, 'Float', 0),
    owner => field(addWidth(owner, 'Float', 1), 'Double', 2),
    owner => { addWidth(owner, 'Float', 1); addWidth(owner, 'Float', 1) },
  ]) {
    const bad = ensemble()
    bad.edit(tree => { damage(row(tree, 0)) })
    expect(() => plan(bad, 0, change(1, 1.5))).toThrow()
  }
})

it('rejects stale edits and partial or corrupted writes before consuming undo or redo', () => {
  const editor = ensemble(), original = editor.current.bytes.slice()
  const old = plan(editor, 0, change(1, 1.5))
  for (const entries of [[], [change(0, 2), change(0, null)], [change(4, 1)], [change(-1, null)],
    ...[NaN, Infinity, -1, 0, '1.5', undefined].map(value => [change(0, 2), change(1, value)])])
    expect(() => editor.edit(plan(editor, 0, ...entries))).toThrow()
  expect(() => plan(editor, 2, change(0, 2))).toThrow()
  expect(() => editor.edit(plan(editor, 0, change(0, null)))).toThrow()
  expect(editor.canUndo).toBe(false)
  editor.edit(old)
  editor.undo()
  const before = editor.current
  expect(() => editor.edit(old)).toThrow()
  const concurrent = plan(editor, 0, change(0, 2))
  expect(() => editor.edit((tree, ...rest) => {
    addWidth(row(tree, 0), 'Double', 1.5)
    return concurrent(tree, ...rest)
  })).toThrow()
  for (const damage of [
    tree => properties(row(tree, 0)).find(prop => attr(prop, 'id') === '1124139520').remove(),
    tree => addWidth(row(tree, 1), 'Double', 3),
    tree => addWidth(row(tree, 0, 2), 'Double', 2),
    tree => field(tree.row('Tracks', tree.order[0]), 'SystemsLayout', '1 3'),
  ]) {
    const changeBoth = plan(editor, 0, change(0, 1.25), change(1, 0.75))
    expect(() => editor.edit((tree, ...rest) => {
      const verify = changeBoth(tree, ...rest)
      damage(tree)
      return verify
    })).toThrow()
    expect(editor.current).toBe(before)
    expect(editor.current.bytes).toEqual(original)
    expect(editor.canRedo).toBe(true)
  }
  editor.redo()
  expect(widths(saved(editor), 0)).toEqual([1, 1.5, 1, 1])
})
