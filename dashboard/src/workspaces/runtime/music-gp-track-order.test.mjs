// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { setAutomation, setBeatText, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { moveTrack, removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { attr, children, field, gpPlace, one, refs, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const parts = 'Content/PartConfiguration', layout = 'Content/LayoutConfiguration'
const at = (track, staff = 0) => ({ track, staff, bar: 0, voice: 0, beat: 0, note: 0 })
const open = bytes => openGpArchive(bytes, { engine, zip })
const saved = editor => open(editor.current.bytes)
const names = editor => editor.current.score.tracks.map(t => t.name)
const playback = editor => {
  const song = midiSourcePattern(importMidiSource(editor.performance().bytes))
  return editor.current.score.tracks.map((_, i) => song.notes.filter(n => n.track === i).map(n => [n.start, n.pitch, n.duration]))
}

function fixture(prepare) {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "Lead" \\instrument 25 :4 0.1 r r r | 1.1 r r r '
    + '\\track "Bass" \\instrument 33 :4 0.4 r r r | 2.4 r r r '
    + '\\track "Rhythm" \\instrument 27 :4 1.6 r r r | 3.6 r r r', new engine.Settings())
  const score = input.readScore()
  score.tracks[0].isVisibleOnMultiTrack = false
  score.tracks[0].staves[0].showNumbered = true
  score.tracks[1].staves[0].showTablature = false
  score.tracks[2].staves[0].showSlash = true
  score.stylesheet.perTrackMultiBarRest = new Set([0])
  prepare?.(score)
  return new engine.exporter.Gp7Exporter().export(score)
}

it('moves a part with its notation, mix, repeated passage and written MIDI attacks, then undoes it once', () => {
  const editor = open(fixture())
  editor.edit(setMark(at(0), 'PalmMuted', true))
  editor.edit(setBeatText(at(2), 'soft', '아'))
  editor.edit(setMeasure(at(0), { start: true, label: 'A', key: 2 }))
  editor.edit(setMeasure({ ...at(0), bar: 1 }, { times: 2 }))
  editor.edit(setAutomation(at(1), 'SustainPedal', 0.5, 'down'))
  editor.edit(tree => { field(tree.row('Tracks', tree.order[2]), 'OtherEditorData', 'keep') })
  const before = editor.current, heard = playback(editor)
  const ids = before.tree.order, original = before.bytes.slice()
  editor.edit(moveTrack(at(2), 0))
  const result = saved(editor)
  const { score, tree } = result.current
  expect(before.bytes).toEqual(original)
  expect(names(result)).toEqual(['Rhythm', 'Lead', 'Bass'])
  expect(tree.order).toEqual([ids[2], ids[0], ids[1]])
  expect(children(one(tree.root, 'Tracks'), 'Track').map(t => attr(t, 'id'))).toEqual(tree.order)
  expect(textOf(tree.row('Tracks', ids[2]), 'OtherEditorData')).toBe('keep')
  expect(score.tracks[0].staves[0].showSlash).toBe(true)
  expect(noteAt(score, at(0)).beat).toMatchObject({ text: 'soft', lyrics: ['아'] })
  expect(noteAt(score, at(1)).isPalmMute).toBe(true)
  expect(score.tracks[1].isVisibleOnMultiTrack).toBe(false)
  expect(score.tracks[1].staves[0].showNumbered).toBe(true)
  expect(score.tracks[2].staves[0].showTablature).toBe(false)
  expect(score.tracks[2].staves[0].bars[0].sustainPedals[0].ratioPosition).toBe(0.5)
  expect(score.stylesheet.perTrackMultiBarRest).toEqual(new Set([1]))
  expect(result.performance().bars.map(row => row.index)).toEqual([0, 1, 0, 1])
  expect(playback(result)).toEqual([heard[2], heard[0], heard[1]])
  editor.undo()
  expect(names(editor)).toEqual(['Lead', 'Bass', 'Rhythm'])
  expect(editor.current.views).toEqual(before.views)
  editor.redo()
  expect(playback(saved(editor))).toEqual(playback(result))
})

it('takes every staff along in both directions and deletes a grand staff as one part', () => {
  const editor = open(fixture(score => {
    const lower = score.tracks.pop()
    score.tracks[0].addStaff(lower.staves[0])
  }))
  const notes = score => [at(0), at(0, 1), at(1)].map(pos => noteAt(score, pos).realValue)
  const original = notes(editor.current.score)
  editor.edit(moveTrack(at(0, 1), 1))
  const { score } = saved(editor).current
  expect(score.tracks.map(t => t.staves.length)).toEqual([1, 2])
  expect([at(1), at(1, 1), at(0)].map(pos => noteAt(score, pos).realValue)).toEqual(original)
  editor.edit(moveTrack(at(1), 0))
  expect(notes(saved(editor).current.score)).toEqual(original)
  editor.edit(removeTrack(at(0, 1)))
  const remaining = saved(editor)
  expect(names(remaining)).toEqual(['Bass'])
  expect(noteAt(remaining.current.score, at(0)).realValue).toBe(original[2])
  expect(remaining.current.tree.masters.every(master => refs(master, 'Bars').length === 1)).toBe(true)
  expect(() => editor.edit(removeTrack(at(0)))).toThrow(/마지막 트랙/)
  editor.undo()
  expect(notes(saved(editor).current.score)).toEqual(original)
})

it('drops only the removed part’s rows, keeping beats and rhythms still shared by a copy', () => {
  const editor = open(fixture())
  editor.edit(copyTrack(at(0), { name: 'Clone', empty: false }))
  const { tree, score } = editor.current
  const removed = gpPlace(tree, score, at(0))
  const voiceId = attr(removed.line, 'id'), beatId = attr(removed.pulse, 'id')
  const heard = playback(editor)
  editor.edit(removeTrack(at(0)))
  const result = saved(editor)
  expect(names(result)).toEqual(['Bass', 'Rhythm', 'Clone'])
  expect(() => result.current.tree.row('Tracks', tree.order[0])).toThrow()
  expect(() => result.current.tree.row('Voices', voiceId)).toThrow()
  expect(result.current.tree.row('Beats', beatId)).toBeTruthy()
  expect(result.current.score.stylesheet.perTrackMultiBarRest).toEqual(new Set([2]))
  expect(playback(result)).toEqual(heard.slice(1))
  result.edit(setMark(at(2), 'PalmMuted', true))
  expect(noteAt(saved(result).current.score, at(2)).isPalmMute).toBe(true)
})

it('preserves full-score-only visibility and opaque trailing bytes through reordering and deletion', () => {
  const files = zip.unzipSync(fixture())
  const fullScore = files[parts].slice(0, 9 + 3)
  new DataView(fullScore.buffer, fullScore.byteOffset, fullScore.byteLength).setUint32(0, 1)
  const extra = [11, 22, 33]
  files[parts] = Uint8Array.from([...fullScore, ...extra])
  files[layout] = Uint8Array.from([...files[layout].slice(0, 6 + 3), ...extra])
  const editor = open(zip.zipSync(files))
  editor.edit(moveTrack(at(0), 2))
  editor.edit(removeTrack(at(0)))
  const { score, views } = saved(editor).current
  expect(score.tracks.map(t => t.isVisibleOnMultiTrack)).toEqual([true, false])
  expect(score.tracks[0].staves[0].showSlash).toBe(true)
  expect(score.tracks[1].staves[0].showNumbered).toBe(true)
  for (const key of [parts, layout]) expect(Array.from(views[key].slice(-extra.length))).toEqual(extra)
})

it('rejects custom part groupings and invalid destinations without discarding redo', () => {
  const files = zip.unzipSync(fixture()), part = files[parts]
  new DataView(part.buffer, part.byteOffset, part.byteLength).setUint32(0, 2)
  const editor = open(zip.zipSync(files))
  editor.edit(setMark(at(1), 'PalmMuted', true))
  editor.undo()
  const before = editor.current
  for (const change of [moveTrack(at(0), 2), removeTrack(at(1)), copyTrack(at(0), { name: 'New', empty: true })])
    expect(() => editor.edit(change)).toThrow(/파트별/)
  for (const change of [moveTrack(at(1), 1), moveTrack(at(1), -1), moveTrack(at(0), 3), removeTrack(at(3))])
    expect(() => editor.edit(change)).toThrow()
  expect(editor.current).toBe(before)
  editor.redo()
  expect(noteAt(saved(editor).current.score, at(1)).isPalmMute).toBe(true)
})

it('refuses to commit if a surviving track receives the wrong notes on reload', () => {
  const editor = open(fixture()), before = editor.current
  const move = moveTrack(at(1), 2)
  expect(() => editor.edit((tree, ...args) => {
    const check = move(tree, ...args)
    const first = tree.masters[0]
    tree.setLinks(first, 'Bars', refs(first, 'Bars').reverse())
    return check
  })).toThrow(/음표/)
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
})
