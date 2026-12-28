// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { tunings } from '../../../../tools/alphatex/studio-sheet.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { copyWritten, deleteWritten, moveWritten, pasteWritten } from '../../../../tools/alphatex/studio-web/gp-range.mjs'
import { setAutomation, setBeatText, setMeasure, tempoAt } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editBeat, editMeasure } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { harmonyOf } from '../../../../tools/alphatex/studio-web/gp-harmony-edit.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { copyTrack } from '../../../../tools/alphatex/studio-web/gp-track-copy.mjs'
import { removeTrack } from '../../../../tools/alphatex/studio-web/gp-track-order.mjs'
import { setTrack } from '../../../../tools/alphatex/studio-web/gp-track.mjs'
import { retuneStaff } from '../../../../tools/alphatex/studio-web/gp-transpose.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { editMix } from '../../../../tools/alphatex/studio-web/gp-mix-edit.mjs'
import { setLyrics } from '../../../../tools/alphatex/studio-web/gp-lyrics.mjs'
import { readVerse } from '../../../../tools/alphatex/studio-web/gp-lyrics-plan.mjs'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { stripAt } from '../../../../tools/alphatex/score-mix.mjs'
import { append, child, children, field, gpPlace, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = (bar, track = 0) => ({ track, staff: 0, bar, voice: 0, beat: 0, note: 0 })
const reopen = archive => openGpArchive(archive.current.bytes, { engine, zip })
function start(prepare) {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString('\\track "A" \\instrument 25 :4 0.1 r r 1.1 | 1.1 r r r | 2.1 r r r | 3.1 r r r '
    + '\\track "B" \\instrument 33 :4 3.4 r r r | 2.4 r r r | 1.4 r r r | 0.4 r r r', new engine.Settings())
  const score = input.readScore()
  prepare?.(score)
  return openGpArchive(new engine.exporter.Gp7Exporter().export(score), { engine, zip })
}
const frets = archive => reopen(archive).current.score.tracks.map(track =>
  track.staves[0].bars.map(bar => bar.voices[0].beats[0].notes[0].fret))

function addSync(tree, bar, frame) {
  const node = append(child(one(tree.root, 'MasterTrack'), 'Automations'), 'Automation')
  field(node, 'Type', 'SyncPoint')
  field(node, 'Bar', bar)
  field(node, 'Position', 0)
  const data = append(node, 'Value')
  field(data, 'BarIndex', bar)
  field(data, 'BarOccurrence', 0)
  field(data, 'FrameOffset', frame)
}

it('keeps all tracks, voice slots and lyrics at copy time across edits, undo and repeated paste', () => {
  const editor = start(), second = { ...at(1), voice: 1 }
  editor.edit(editBeat(at(1), 'voice', { duration: 'Half' }))
  editor.edit(editPitch(second, 'add', { string: 6, fret: 5 }))
  editor.edit(setBeatText(second, 'pizz.', '아'))
  const block = copyWritten(editor.current, 1, 2)
  expect(block).toEqual({ first: 1, last: 2, length: 2 })
  editor.edit(editPitch(at(1), 'move', { string: 1, fret: 7 }))
  editor.edit(editBeat(second, 'dropVoice'))
  editor.edit(pasteWritten(block, 4))
  expect(frets(editor)).toEqual([[0, 7, 2, 3, 1, 2], [3, 2, 1, 0, 2, 1]])
  const copy = reopen(editor).current.score
  expect(noteAt(copy, { ...second, bar: 4 })).toMatchObject({ fret: 5,
    beat: { duration: engine.model.Duration.Half, text: 'pizz.', lyrics: ['아'] } })
  expect(copy.tracks[0].staves[0].bars.every(b => b.voices.length === 2)).toBe(true)
  editor.undo()
  expect(frets(editor)[0]).toEqual([0, 7, 2, 3])
  editor.redo()
  editor.edit(pasteWritten(block, 0))
  editor.edit(editPitch(at(0), 'move', { string: 1, fret: 9 }))
  expect(frets(editor)[0]).toEqual([9, 2, 0, 7, 2, 3, 1, 2])
})

it('pastes a filtered ensemble twice without changing the clipboard, and undoes both at once', () => {
  const editor = start()
  editor.edit(setMeasure(at(1), { label: 'B', section: '중간' }))
  editor.edit(setBeatText(at(1), 'soft', '음'))
  editor.edit(setAutomation(at(1), 'Tempo', 0.5, 90, false, '2'))
  editor.edit(editMix(null, { kind: 'pan', bar: 1, track: 0, position: 0.25, value: 96, linear: false }))
  const clip = copyWritten(editor.current, 1, 1)
  const original = frets(editor)
  editor.edit(pasteWritten(clip, 4, { times: 2, exclude: ['text', 'section', 'master', 'track'] }))
  expect(frets(editor)).toEqual([[0, 1, 2, 3, 1, 1], [3, 2, 1, 0, 2, 2]])
  const filtered = reopen(editor).current
  for (const i of [4, 5]) {
    expect(noteAt(filtered.score, at(i)).beat.text).toBeFalsy()
    expect(noteAt(filtered.score, at(i)).beat.lyrics).toEqual(['음'])
    expect(filtered.score.masterBars[i].section).toBeFalsy()
    expect(tempoAt(filtered.tree, i, 0.5).bpm).toBe('')
  }
  expect(filtered.mix).toHaveLength(1)
  editor.undo()
  expect(frets(editor)).toEqual(original)
  const before = editor.current
  for (const options of [{ times: 0 }, { times: 1.5 }, { exclude: ['unknown'] }])
    expect(() => editor.edit(pasteWritten(clip, 4, options))).toThrow()
  expect(editor.current).toBe(before)
  expect(editor.canRedo).toBe(true)
  editor.edit(pasteWritten(clip, 4))
  const full = reopen(editor).current
  expect(noteAt(full.score, at(4)).beat.text).toBe('soft')
  expect(full.score.masterBars[4].section.text).toBe('중간')
  expect(tempoAt(full.tree, 4, 0.5).bpm).toBe('90')
  expect(full.mix.some(p => p.bar === 4 && p.position === 0.25 && p.value === 96)).toBe(true)
})

it('moves across either edge in original coordinates and undoes a whole deletion in one step', () => {
  const editor = start()
  editor.edit(moveWritten(1, 2, 4))
  expect(frets(editor)).toEqual([[0, 3, 1, 2], [3, 0, 2, 1]])
  editor.edit(moveWritten(2, 3, 0))
  expect(frets(editor)).toEqual([[1, 2, 0, 3], [2, 1, 3, 0]])
  editor.edit(deleteWritten(0, 2))
  expect(frets(editor)).toEqual([[3], [0]])
  editor.undo()
  expect(frets(editor)).toEqual([[1, 2, 0, 3], [2, 1, 3, 0]])
  editor.redo()
  expect(frets(editor)).toEqual([[3], [0]])
})

it('pastes a cut passage after its original measures have disappeared', () => {
  const editor = start()
  editor.edit(setAutomation(at(1), 'Tempo', 0, 88))
  const block = copyWritten(editor.current, 1, 2, { cut: true })
  editor.edit(deleteWritten(1, 2))
  expect(frets(editor)).toEqual([[0, 3], [3, 0]])
  editor.edit(pasteWritten(block, 2))
  expect(frets(editor)).toEqual([[0, 3, 1, 2], [3, 0, 2, 1]])
  expect(tempoAt(reopen(editor).current.tree, 2).bpm).toBe('88')
})

it('rejects other sessions, forged clips, changed instruments and invalid ranges without using history', () => {
  const editor = start(), block = copyWritten(editor.current, 1, 2)
  const other = reopen(editor), initial = other.current
  expect(() => other.edit(pasteWritten(block, 4))).toThrow(/악보/)
  expect(other.current).toBe(initial)
  expect(other.canUndo).toBe(false)
  editor.edit(deleteWritten(0, 0))
  editor.undo()
  const unchanged = editor.current
  for (const change of [pasteWritten({ ...block }, 0), pasteWritten(block, 5), moveWritten(1, 2, 2),
    moveWritten(1, 2, 3), moveWritten(0, 0, -1), deleteWritten(0, 3), deleteWritten(2, 1), deleteWritten(0.5, 2)])
    expect(() => editor.edit(change)).toThrow()
  expect(() => copyWritten(editor.current, -1, 0)).toThrow()
  expect(editor.current).toBe(unchanged)
  expect(editor.canRedo).toBe(true)
  expect(editor.dirty).toBe(false)
  editor.edit(copyTrack(at(0), { name: 'Third', empty: true }))
  const extra = editor.current
  expect(() => editor.edit(pasteWritten(block, 0))).toThrow(/트랙/)
  expect(editor.current).toBe(extra)
  editor.undo()
  editor.edit(setTrack(at(0), { program: 31 }))
  expect(() => editor.edit(pasteWritten(block, 0))).toThrow(/트랙/)
  editor.undo()
  editor.edit(retuneStaff(at(0), { tuning: tunings['Drop D'], capo: 0, keep: 'frets' }))
  const tuned = editor.current
  expect(() => editor.edit(pasteWritten(block, 0))).toThrow(/조율/)
  expect(editor.current).toBe(tuned)
  editor.undo()
  editor.edit(setTrack(at(0), { name: 'Guitar' }))
  editor.edit(pasteWritten(block, 4))
  expect(frets(editor)[1]).toEqual([3, 2, 1, 0, 2, 1])
})

it('never pastes music and mixer changes into a replacement that reuses the part number and instrument', () => {
  const editor = start(), third = at(1, 2), name = 'Guitar'
  editor.edit(copyTrack(at(0), { name, empty: false }))
  editor.edit(editPitch(third, 'move', { string: 1, fret: 7 }))
  const pan = { kind: 'pan', bar: 1, track: 2, position: 0.25, value: 96, linear: false }
  editor.edit(editMix(null, pan))
  const original = editor.current.tree, id = original.order[2]
  const block = copyWritten(editor.current, 1, 1)
  editor.edit(removeTrack(third))
  editor.edit(copyTrack(at(0), { name, empty: true }))
  editor.edit(editMeasure(0, 'insert'))
  editor.undo()
  const replacement = editor.current
  expect(replacement.tree.order).toEqual(original.order)
  expect(replacement.tree.parts.get(id)).not.toBe(original.parts.get(id))
  for (const options of [{}, { times: 2, exclude: ['track'] }])
    expect(() => editor.edit(pasteWritten(block, 0, options))).toThrow(/교체/)
  expect(editor.current).toBe(replacement)
  expect(editor.canRedo).toBe(true)
  const saved = reopen(editor).current
  expect(saved.score.tracks[2].staves[0].bars.every(bar => bar.isEmpty)).toBe(true)
  expect(saved.mix).toEqual([])
  editor.undo()
  editor.undo()
  expect(editor.current.tree.parts.get(id)).toBe(original.parts.get(id))
  editor.edit(editMeasure(2, 'duplicate'))
  editor.edit(pasteWritten(block, 5))
  const restored = reopen(editor).current
  expect(noteAt(restored.score, at(5, 2)).fret).toBe(7)
  expect(restored.mix).toContainEqual({ ...pan, bar: 5 })
})

it('rejects a cut or insertion through a tie but can move and copy both ends together', () => {
  const editor = start(), last = { ...at(0), beat: 3 }
  editor.edit(tieForward(last))
  const tied = editor.current, separate = copyWritten(tied, 2, 3)
  expect(() => copyWritten(tied, 1, 2)).toThrow(/붙임줄/)
  for (const change of [deleteWritten(0, 0), moveWritten(0, 0, 4), moveWritten(2, 3, 1), pasteWritten(separate, 1)])
    expect(() => editor.edit(change)).toThrow(/붙임줄/)
  expect(editor.current).toBe(tied)
  const block = copyWritten(tied, 0, 1)
  editor.edit(moveWritten(0, 1, 4))
  editor.edit(pasteWritten(block, 0))
  const { score } = reopen(editor).current
  for (const bar of [0, 4]) {
    const origin = noteAt(score, { ...last, bar })
    expect(origin.tieDestination).toBe(noteAt(score, at(bar + 1)))
  }
})

it('retains complete first and second endings and protects a partial repeat', () => {
  const editor = start()
  editor.edit(setMeasure(at(0), { start: true, label: 'A', key: 2 }))
  editor.edit(setMeasure(at(1), { times: 2, endings: '1' }))
  editor.edit(setMeasure(at(2), { endings: '2' }))
  const initial = editor.current
  expect(() => copyWritten(initial, 0, 1)).toThrow(/반복/)
  expect(() => editor.edit(deleteWritten(1, 2))).toThrow(/반복/)
  for (const index of [0, 1, 2]) expect(() => editor.edit(editMeasure(index, 'remove'))).toThrow(/반복/)
  expect(editor.current).toBe(initial)
  const repeat = copyWritten(initial, 0, 2)
  editor.edit(pasteWritten(repeat, 4))
  const saved = reopen(editor)
  expect(saved.current.score.masterBars[4].section.marker).toBe('A')
  expect(saved.current.score.tracks[0].staves[0].bars[4].keySignature).toBe(2)
  expect(saved.performance().bars.map(bar => bar.index)).toEqual([0, 1, 0, 2, 3, 4, 5, 4, 6])
  editor.edit(deleteWritten(0, 2))
  expect(reopen(editor).performance().bars.map(bar => bar.index)).toEqual([0, 1, 2, 1, 3])
})

it('duplicates music at either repeat sign without cloning the route or the section', () => {
  const editor = start()
  editor.edit(setMeasure(at(0), { start: true, label: 'A', target: 'Segno' }))
  editor.edit(setMeasure(at(1), { times: 2 }))
  for (const [index, operation, order] of [
    [0, 'insert', [0, 1, 2, 0, 1, 2, 3, 4]],
    [0, 'duplicate', [0, 1, 2, 0, 1, 2, 3, 4]],
    [1, 'duplicate', [0, 1, 0, 1, 2, 3, 4]],
  ]) {
    editor.edit(editMeasure(index, operation))
    const saved = reopen(editor), { score, tree } = saved.current
    expect(saved.performance().bars.map(bar => bar.index)).toEqual(order)
    const added = score.masterBars[index + 1]
    expect(added.isRepeatStart || added.isRepeatEnd || added.section).toBeFalsy()
    expect(textOf(one(tree.masters[0], 'Directions'), 'Target')).toBe('Segno')
    expect(one(tree.masters[index + 1], 'Directions')).toBeUndefined()
    for (const [track, part] of score.tracks.entries()) {
      if (operation === 'insert') expect(part.staves[0].bars[1].isEmpty).toBe(true)
      else expect(noteAt(score, at(index + 1, track)).fret).toBe(noteAt(score, at(index, track)).fret)
    }
    editor.undo()
  }
  const self = start()
  self.edit(setMeasure(at(1), { start: true, times: 2 }))
  self.edit(editMeasure(1, 'remove'))
  expect(reopen(self).performance().bars.map(bar => bar.index)).toEqual([0, 1, 2])
})

it('protects a navigation target and rejects a damaged surviving measure before publishing an edit', () => {
  const editor = start()
  editor.edit(setMeasure(at(1), { target: 'Segno' }))
  editor.edit(setMeasure(at(3), { jump: 'DaSegno' }))
  const before = editor.current
  expect(() => editor.edit(editMeasure(1, 'remove'))).toThrow(/목적지/)
  for (const op of ['insert', 'duplicate', 'remove']) {
    expect(() => editor.edit((tree, score) => {
      const last = tree.masters.at(-1)
      const verify = editMeasure(0, op)(tree, score)
      field(last, 'Time', '3/4')
      return verify
    })).toThrow(/기보/)
    expect(editor.current).toBe(before)
  }
})

it('restores the original mix at the copied downbeat and persists the second part, tempo and harmony independently', () => {
  const editor = start()
  const choice = { tonic: 'C', scale: 'dorian', label: '후렴', chord: 'Cm7' }
  const pan = { kind: 'pan', bar: 1, track: 1, position: 0.25, value: 96, linear: false }
  const initial = stripAt(editor.current.score.tracks[1], 'pan')
  expect(initial).not.toBe(pan.value)
  editor.setHarmony({ first: 1, last: 1 }, choice)
  editor.edit(editMix(null, pan))
  editor.edit(setAutomation(at(1), 'Tempo', 0.5, 90, false, '2'))
  editor.edit(tree => { addSync(tree, 1, 44100) })
  editor.edit(editMeasure(1, 'duplicate'))
  const choices = harmonyOf(editor.current.tree)
  const saved = openGpArchive(editor.current.bytes, { engine, zip, harmony: choices })
  expect([...harmonyOf(saved.current.tree)]).toEqual([[1, choice], [2, choice]])
  const { mix, tree } = saved.current
  expect(mix.filter(p => p.position === pan.position)).toEqual([pan, { ...pan, bar: 2 }])
  expect(mix.find(p => p.bar === 2 && p.position === 0)).toMatchObject({ track: 1, kind: 'pan', value: initial })
  for (const i of [1, 2]) expect(tempoAt(tree, i, 0.5).bpm).toBe('90')
  const points = children(one(one(tree.root, 'MasterTrack'), 'Automations'), 'Automation')
  expect(points.filter(p => textOf(p, 'Type') === 'SyncPoint').map(p => textOf(p, 'Bar'))).toEqual(['1'])
  editor.undo()
  expect(editor.current.mix).toEqual([pan])
  expect([...harmonyOf(editor.current.tree)]).toEqual([[1, choice]])
  editor.redo()
  expect(reopen(editor).current.mix).toEqual(mix)
  editor.undo()
  editor.edit(editMeasure(1, 'remove'))
  expect(reopen(editor).current.mix).toEqual([{ ...pan, position: 0 }])
  expect(harmonyOf(editor.current.tree).size).toBe(0)
})

it('moves tempo, pedal and sync points by written measure and restores the tempo at the join', () => {
  const editor = start()
  editor.edit(setAutomation(at(0), 'Tempo', 0, 110))
  editor.edit(setAutomation(at(1), 'Tempo', 0.5, 90, true, '3'))
  editor.edit(setAutomation(at(1, 1), 'SustainPedal', 0.5, 'down'))
  editor.edit(setAutomation(at(2, 1), 'SustainPedal', 0.75, 'up'))
  editor.edit(tree => addSync(tree, 1, 44100))
  const original = editor.current
  expect(() => copyWritten(original, 0, 1, { cut: true })).toThrow(/동기화점/)
  expect(editor.current).toBe(original)
  expect(copyWritten(original, 2, 3, { cut: true }).length).toBe(2)
  const block = copyWritten(editor.current, 1, 2)
  editor.edit(moveWritten(1, 2, 4))
  const saved = reopen(editor).current
  expect(tempoAt(saved.tree, 1).bpm).toBe('90')
  expect(tempoAt(saved.tree, 2).bpm).toBe('110')
  expect(tempoAt(saved.tree, 2, 0.5)).toEqual({ bpm: '90', unit: '3', linear: true })
  expect(saved.score.masterBars[2].tempoAutomations.at(-1).value).toBe(135)
  const pedals = saved.score.tracks[1].staves[0].bars[2].sustainPedals
  expect(pedals.some(p => p.pedalType === engine.model.SustainPedalMarkerType.Down && p.ratioPosition === 0.5)).toBe(true)
  editor.edit(pasteWritten(block, 1))
  const { tree } = reopen(editor).current
  expect(tempoAt(tree, 1, 0.5).bpm).toBe('90')
  const points = children(one(one(tree.root, 'MasterTrack'), 'Automations'), 'Automation')
    .filter(node => textOf(node, 'Type') === 'SyncPoint')
  expect(points).toHaveLength(1)
  expect(textOf(points[0], 'Bar')).toBe('4')
  expect(textOf(one(points[0], 'Value'), 'BarIndex')).toBe('4')
  editor.edit(deleteWritten(1, 4))
  const trimmed = reopen(editor).current
  expect(tempoAt(trimmed.tree, 1).bpm).toBe('90')
  expect(trimmed.score.masterBars.every(m => !m.syncPoints?.length)).toBe(true)
})

it('inserts a silent lead-in once, retaining the original repeat, words, attack times, mix and backing point', () => {
  const editor = start()
  const choice = { tonic: 'C', scale: 'dorian', label: '시작', chord: 'Cm7' }
  const point = { kind: 'pan', bar: 0, track: 1, position: 0.25, value: 96, linear: false }
  editor.edit(setAutomation(at(0), 'Tempo', 0, 86, false, '2'))
  editor.edit(setAutomation(at(1), 'Tempo', 0.5, 100))
  editor.edit(setMeasure(at(0), { label: 'A', section: '노래', key: 2 }))
  editor.edit(setMeasure(at(1), { times: 2 }))
  editor.edit(setLyrics(at(0), { verse: 0, start: 0, text: '[메모] 라 솔' }))
  editor.edit(editMix(null, point))
  editor.edit(tree => { addSync(tree, 1, 1234) })
  editor.setHarmony({ first: 0, last: 0 }, choice)
  const notes = (archive, offset = 0) => midiSourcePattern(importMidiSource(archive.performance().bytes)).notes
    .map(note => [note.track, note.pitch, note.start + offset, note.duration])
  const before = editor.current
  const played = notes(editor, 2 * 4 * ticksPerQuarter)
  editor.edit(editMeasure(0, 'insertBefore', 2))
  const saved = reopen(editor)
  const { tree, score, mix } = saved.current
  expect(score.masterBars).toHaveLength(6)
  for (const track of score.tracks) {
    const bars = track.staves[0].bars
    expect(bars).toHaveLength(6)
    expect(bars.slice(0, 2).every(bar => bar.isEmpty && bar.keySignature === 2)).toBe(true)
  }
  expect(score.masterBars[0].section).toBeFalsy()
  expect(score.masterBars[2].section?.text).toBe('노래')
  expect(score.masterBars[2].isRepeatStart).toBe(true)
  expect(saved.performance().bars.map(bar => bar.index)).toEqual([0, 1, 2, 3, 2, 3, 4, 5])
  expect(notes(saved)).toEqual(played)
  expect(score.tempo).toBe(86)
  expect(tempoAt(tree, 2).bpm).toBe('86')
  expect(tempoAt(tree, 3, 0.5).bpm).toBe('100')
  expect(readVerse(tree, score, at(0), 0)).toMatchObject({ start: 2, text: '[메모] 라 솔', printed: { start: 2 } })
  expect(mix).toEqual([{ ...point, bar: 2 }])
  expect([...harmonyOf(editor.current.tree)]).toEqual([[2, choice]])
  expect(editor.current.measureKeys.slice(2)).toEqual(before.measureKeys)
  const sync = children(one(one(tree.root, 'MasterTrack'), 'Automations'), 'Automation')
    .filter(row => textOf(row, 'Type') === 'SyncPoint')
  expect(sync).toHaveLength(1)
  expect([textOf(sync[0], 'Bar'), textOf(one(sync[0], 'Value'), 'BarIndex'),
    textOf(one(sync[0], 'Value'), 'FrameOffset')]).toEqual(['3', '3', '1234'])
  editor.undo()
  expect([...editor.current.gpif]).toEqual([...before.gpif])
  editor.redo()
  expect(notes(reopen(editor))).toEqual(played)
})

it.each([['insertBefore', 1], ['insert', 2]])('uses the selected meter for %s and leaves earlier verse positions alone', (op, first) => {
  const editor = start()
  editor.edit(setMeasure(at(1), { numerator: 3, denominator: 4 }))
  editor.edit(setLyrics(at(0), { verse: 0, start: 0, text: '라' }))
  editor.edit(setLyrics(at(1, 1), { verse: 1, start: 1, text: '아' }))
  editor.edit(editMeasure(1, op, 3))
  const { tree, score } = reopen(editor).current
  expect(score.masterBars.map(b => b.timeSignatureNumerator)).toEqual([4, 3, 3, 3, 3, 4, 4])
  expect(readVerse(tree, score, at(0), 0).start).toBe(0)
  expect(readVerse(tree, score, at(0, 1), 1).start).toBe(first === 1 ? 4 : 1)
  for (const track of score.tracks) {
    const inserted = track.staves[0].bars.filter(b => b.isEmpty)
    expect(inserted.map(b => b.index)).toEqual([first, first + 1, first + 2])
  }
})

it('preserves redo when counts, pickup or a connected pair forbid a blank insertion', () => {
  const editor = start()
  editor.edit(tieForward({ ...at(0), beat: 3 }))
  editor.edit(editMeasure(3, 'insert'))
  editor.undo()
  const before = editor.current
  for (const count of [0, NaN, 1.25, 100]) expect(() => editor.edit(editMeasure(0, 'insertBefore', count))).toThrow(/마디 수/)
  expect(() => editor.edit(editMeasure(1, 'insertBefore', 2))).toThrow(/붙임줄/)
  expect(editor.current).toBe(before)
  expect(editor.canRedo).toBe(true)
  editor.edit(tree => { child(one(tree.root, 'MasterTrack'), 'Anacrusis') })
  const pickup = editor.current
  expect(() => editor.edit(editMeasure(0, 'insertBefore'))).toThrow(/못갖춘마디/)
  expect(editor.current).toBe(pickup)
})

it('checks oversized copied staff fields before allocating repeated rows', () => {
  const source = start()
  source.edit(tree => { field(tree.at(tree.masters[0], 'Bars', 0, true), 'OtherEditorData', 'x'.repeat(3072)) })
  class Settings extends engine.Settings {
    constructor() {
      super()
      this.importer.maxDecodingBufferSize = 128 * 1024
    }
  }
  const editor = openGpArchive(source.current.bytes, { engine: { ...engine, Settings }, zip })
  const before = editor.current
  let copy
  expect(() => editor.edit((draft, ...args) => {
    copy = draft
    return editMeasure(0, 'insertBefore', 99)(draft, ...args)
  })).toThrow(/읽기 한도/)
  expect(copy.doc.getElementsByTagName('Bar')).toHaveLength(before.tree.doc.getElementsByTagName('Bar').length)
  expect(editor.current).toBe(before)
  expect(editor.canUndo).toBe(false)
})

it('makes an implicit repeat opening explicit if an insertion would extend it', () => {
  const editor = start()
  editor.edit(setMeasure(at(1), { times: 2 }))
  editor.edit(pasteWritten(copyWritten(editor.current, 3, 3), 0))
  const saved = reopen(editor)
  expect(saved.current.score.masterBars[1].isRepeatStart).toBe(true)
  expect(saved.performance().bars.map(b => b.index)).toEqual([0, 1, 2, 1, 2, 3, 4])
})

it('retains local techniques and unknown GPIF properties but protects connected slides', () => {
  const editor = start()
  editor.edit(setMark(at(1), 'PalmMuted', true))
  editor.edit(setMark(at(1), 'SlideOut', '1'))
  editor.edit((tree, score) => {
    const { head } = gpPlace(tree, score, at(1), 'note')
    field(head, 'OtherEditorData', 'keep')
  })
  expect(() => copyWritten(editor.current, 1, 1)).toThrow(/슬라이드/)
  for (const [bar, operation] of [[1, 'insert'], [1, 'duplicate'], [2, 'duplicate'], [2, 'remove']])
    expect(() => editor.edit(editMeasure(bar, operation))).toThrow(/슬라이드/)
  const block = copyWritten(editor.current, 1, 2)
  editor.edit(pasteWritten(block, 0))
  const { tree, score } = reopen(editor).current
  const first = noteAt(score, at(0))
  expect(first.isPalmMute).toBe(true)
  expect(first.slideTarget).toBe(noteAt(score, at(1)))
  expect(textOf(gpPlace(tree, score, at(0)).head, 'OtherEditorData')).toBe('keep')
})

it('restores an implicit initial tempo and releases a copied pedal before the former first bar', () => {
  const editor = start()
  editor.edit(setAutomation(at(0), 'Tempo', 0, null))
  const initial = editor.current.score.tempo
  editor.edit(setAutomation(at(2), 'Tempo', 0, 83))
  editor.edit(setAutomation(at(2, 1), 'SustainPedal', 0, 'down'))
  const block = copyWritten(editor.current, 2, 2)
  editor.edit(setAutomation(at(2), 'Tempo', 0, 91))
  editor.edit(pasteWritten(block, 0))
  const { tree, score } = reopen(editor).current
  expect(score.tempo).toBe(83)
  expect(tempoAt(tree, 1).bpm).toBe(String(initial))
  expect(tempoAt(tree, 3).bpm).toBe('91')
  expect(score.tracks[1].staves[0].bars[1].sustainPedals.some(p =>
    p.ratioPosition === 0 && p.pedalType === engine.model.SustainPedalMarkerType.Up)).toBe(true)
})

it('keeps a pickup first and removes its marker on deletion', () => {
  const editor = start()
  editor.edit(tree => { child(one(tree.root, 'MasterTrack'), 'Anacrusis') })
  expect(() => editor.edit(moveWritten(0, 1, 4))).toThrow(/못갖춘마디/)
  const block = copyWritten(editor.current, 1, 2)
  expect(() => editor.edit(pasteWritten(block, 0))).toThrow(/못갖춘마디/)
  editor.edit(deleteWritten(0, 1))
  expect(reopen(editor).current.score.masterBars[0].isAnacrusis).toBe(false)
})

it('copies both staves of a part and keeps a lower-staff simile next to its source', () => {
  const editor = start(score => {
    const second = score.tracks.pop()
    score.tracks[0].addStaff(second.staves[0])
  })
  editor.edit((tree, score) => {
    const lower = gpPlace(tree, score, { ...at(2), staff: 1 }, 'bar')
    field(lower.measure, 'SimileMark', 'Simple')
  })
  expect(() => copyWritten(editor.current, 2, 2)).toThrow(/마디 반복/)
  const original = editor.current
  for (const op of ['insert', 'duplicate', 'remove'])
    expect(() => editor.edit(editMeasure(1, op))).toThrow(/마디 반복/)
  expect(editor.current).toBe(original)
  const block = copyWritten(editor.current, 1, 2)
  expect(() => editor.edit(pasteWritten(block, 2))).toThrow(/마디 반복/)
  editor.edit(pasteWritten(block, 0))
  const { staves } = reopen(editor).current.score.tracks[0]
  expect(staves.map(staff => staff.bars[0].voices[0].beats[0].notes[0].fret)).toEqual([1, 2])
  expect(staves[1].bars[1].simileMark).toBe(engine.model.SimileMark.Simple)
})

it('protects both originals and both signs of a double simile in another part', () => {
  const editor = start()
  editor.edit((tree, score) => {
    for (const [bar, name] of [[2, 'FirstOfDouble'], [3, 'SecondOfDouble']])
      field(gpPlace(tree, score, at(bar, 1), 'bar').measure, 'SimileMark', name)
  })
  const before = editor.current
  for (const index of [0, 1, 2]) expect(() => editor.edit(editMeasure(index, 'insert'))).toThrow(/마디 반복/)
  for (const index of [0, 1, 2, 3]) {
    expect(() => editor.edit(editMeasure(index, 'remove'))).toThrow(/마디 반복/)
    expect(() => editor.edit(editMeasure(index, 'duplicate'))).toThrow(/마디 반복/)
  }
  expect(editor.current).toBe(before)
  editor.edit(editMeasure(3, 'insert'))
  const bars = reopen(editor).current.score.tracks[1].staves[0].bars
  const { None, FirstOfDouble, SecondOfDouble } = engine.model.SimileMark
  expect(bars.map(b => b.simileMark)).toEqual([None, None, FirstOfDouble, SecondOfDouble, None])
  expect(bars.at(-1).isEmpty).toBe(true)
})

it('keeps a legato across two bars of the second voice, including when editing a different instrument', () => {
  const editor = start()
  const first = { ...at(0, 1), voice: 1 }, last = { ...at(1, 1), voice: 1 }
  for (const pos of [first, last]) {
    editor.edit(editBeat(pos, 'insert', { duration: 'Whole' }))
    editor.edit(editPitch(pos, 'add', { string: 1, fret: 0 }))
  }
  editor.edit((tree, score) => {
    for (const pos of [first, last]) {
      const link = child(gpPlace(tree, score, pos, 'beat').pulse, 'Legato')
      link.setAttribute('origin', String(pos === first))
      link.setAttribute('destination', String(pos === last))
    }
  })
  expect(noteAt(editor.current.score, last).beat.isLegatoDestination).toBe(true)
  editor.edit(editMeasure(1, 'insert'))
  editor.undo()
  const before = editor.current
  for (const edit of [editMeasure(0, 'insert'), editMeasure(0, 'duplicate'), editMeasure(1, 'duplicate'),
    editMeasure(0, 'remove'), editMeasure(1, 'remove'), deleteWritten(1, 1), moveWritten(3, 3, 1)])
    expect(() => editor.edit(edit)).toThrow(/레가토/)
  expect(() => copyWritten(before, 0, 0)).toThrow(/레가토/)
  expect(editor.current).toBe(before)
  expect(editor.canRedo).toBe(true)
  editor.edit(pasteWritten(copyWritten(before, 0, 1), 4))
  const { score } = reopen(editor).current
  for (const bar of [0, 4]) {
    const startBeat = noteAt(score, { ...first, bar }).beat
    const endBeat = noteAt(score, { ...last, bar: bar + 1 }).beat
    expect(startBeat.nextBeat).toBe(endBeat)
    expect(endBeat.isLegatoDestination).toBe(true)
  }
})

it('carries the selected track sound and restores the original initial instrument independently', () => {
  const editor = start(score => {
    const beat = score.tracks[0].staves[0].bars[1].voices[0].beats[0]
    beat.automations.push(engine.model.Automation.buildInstrumentAutomation(false, 0, 48))
  })
  editor.edit(pasteWritten(copyWritten(editor.current, 2, 2), 0))
  const { score } = reopen(editor).current
  const changes = (bar, track = 0) => noteAt(score, at(bar, track)).beat.automations
    .filter(a => a.type === engine.model.AutomationType.Instrument).map(a => a.value)
  expect(changes(0)).toContain(48)
  expect(changes(1)).toContain(25)
  expect(changes(2)).toContain(48)
  expect(changes(0, 1)).not.toContain(48)
})

it('cancels reversed audio anchors and any reopened meter mismatch without consuming redo', () => {
  const editor = start()
  editor.edit(tree => {
    addSync(tree, 0, 0)
    addSync(tree, 2, 88200)
  })
  editor.edit(deleteWritten(3, 3))
  editor.undo()
  const initial = editor.current
  expect(() => editor.edit(moveWritten(0, 0, 4))).toThrow(/동기화점/)
  const move = moveWritten(3, 3, 1)
  expect(() => editor.edit((tree, ...rest) => {
    const check = move(tree, ...rest)
    field(tree.masters[1], 'Time', '3/4')
    return check
  })).toThrow(/기보/)
  expect(editor.current).toBe(initial)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(frets(editor)[0]).toEqual([0, 1, 2])
})
