// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { setAutomation, setBeatText, setCredits, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editMeasure, editBeat } from '../../../../tools/alphatex/studio-web/gp-rhythm.mjs'
import { editPitch, noteAt, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { setMark } from '../../../../tools/alphatex/studio-web/gp-marks.mjs'
import { writtenPosition } from '../../../../tools/alphatex/studio-web/gp-preview.mjs'
import { field } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { importMidiSource, midiSourcePattern, tempoEvent } from '../../../../tools/alphatex/midi-source.mjs'

const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const start = () => {
  const input = new engine.importer.AlphaTexImporter()
  input.initFromString(String.raw`\track "A" \instrument 25 :4 0.1 0.1 r r | 0.1 r r r | r r r r
    \track "B" \instrument 33 :4 0.4 r r r | r r r r | r r r r`, new engine.Settings())
  return openGpArchive(new engine.exporter.Gp7Exporter().export(input.readScore()), { engine, zip })
}
const played = editor => midiSourcePattern(importMidiSource(editor.performance().bytes))

it('auditions solo and mute without losing the other tracks in an export', () => {
  const editor = start()
  const listen = () => midiSourcePattern(importMidiSource(editor.performance({ listen: true }).bytes))
  const set = (index, value) => editor.edit(tree => {
    field(tree.row('Tracks', tree.order[index]), 'PlaybackState', value)
  })
  expect(played(editor).notes).toHaveLength(4)
  set(1, 'Solo')
  expect(listen().notes.map(n => n.track)).toEqual([1])
  set(1, 'Mute')
  expect(listen().notes.map(n => n.track)).toEqual([0, 0, 0])
  set(0, 'Mute')
  expect(listen).toThrow(/음소거/)
  expect(played(editor).notes).toHaveLength(4)
})

it('opens the selected beat and follows the matching pitch into a second voice', () => {
  const editor = start()
  editor.edit(editBeat(at, 'voice', { duration: 'Half' }))
  const bass = { ...at, voice: 1 }
  editor.edit(editPitch(bass, 'add', { string: 6, fret: 0 }))
  const { score } = editor.current
  expect(writtenPosition(score, { track: 0, bar: 0, quarters: 0, pitch: 40 })).toEqual(bass)
  expect(writtenPosition(score, { track: 0, bar: 0, quarters: 1, pitch: 64 })).toEqual({ ...at, beat: 1 })
  expect(writtenPosition(score, { track: 0, bar: 0, quarters: 2.5 })).toEqual({ ...at, beat: 2 })
})

it('keeps written measures distinct from two played endings and reopens the selected text and key', () => {
  const editor = start()
  editor.edit(setCredits({ Title: 'A & B <연습>', Artist: '악보 확인' }))
  editor.edit(setMeasure(at, { start: true, label: 'A', section: '처음', key: 2 }))
  editor.edit(setMeasure({ ...at, bar: 1 }, { times: 2, endings: '1' }))
  editor.edit(setMeasure({ ...at, bar: 2 }, { endings: '2' }))
  editor.edit(setBeatText(at, '부드럽게', '아'))
  editor.edit(setBeatText(at, undefined, '오', 1))
  const reread = openGpArchive(editor.current.bytes, { engine, zip })
  const score = reread.current.score
  expect(score.title).toBe('A & B <연습>')
  expect(score.masterBars).toHaveLength(3)
  expect(score.masterBars[0].section).toMatchObject({ marker: 'A', text: '처음' })
  expect(score.masterBars[1].alternateEndings).toBe(1)
  expect(score.masterBars[2].alternateEndings).toBe(2)
  expect(score.tracks[0].staves[0].bars[0].keySignature).toBe(2)
  expect(noteAt(score, at).beat).toMatchObject({ text: '부드럽게', lyrics: ['아', '오'] })
  expect(reread.performance().bars.map(bar => bar.index)).toEqual([0, 1, 0, 2])
  expect(() => editor.edit(setMeasure(at, { times: 1 }))).toThrow()
  expect(() => editor.edit(setMeasure(at, { endings: '1, 9' }))).toThrow()
})

it('moves the tempo, keeps all tracks aligned and edits only the copied beat', () => {
  const editor = start()
  editor.edit(setAutomation({ ...at, bar: 1 }, 'Tempo', 0, 93))
  editor.edit(editMeasure(0, 'duplicate'))
  editor.edit(editPitch({ ...at, bar: 1 }, 'move', { string: 1, fret: 3 }))
  expect(noteAt(editor.current.score, at).fret).toBe(0)
  expect(noteAt(editor.current.score, { ...at, bar: 1 }).fret).toBe(3)
  const micros = Math.round(60_000_000 / 93)
  expect(played(editor).events.map(tempoEvent).filter(Boolean).at(-1)).toMatchObject({ tick: 7680, micros })
  editor.edit(editMeasure(0, 'insert'))
  for (const track of editor.current.score.tracks) {
    expect(track.staves[0].bars).toHaveLength(5)
    expect(track.staves[0].bars[1].isEmpty).toBe(true)
  }
  editor.edit(editMeasure(1, 'remove'))
  editor.edit(editMeasure(1, 'remove'))
  expect(editor.current.score.masterBars).toHaveLength(3)
  expect(played(editor).events.map(tempoEvent).filter(Boolean).at(-1)).toMatchObject({ tick: 3840, micros })
})

it('changes rhythm without affecting a shared rhythm or another voice', () => {
  const editor = start()
  editor.edit(editBeat(at, 'voice', { duration: 'Half' }))
  const second = { ...at, voice: 1 }
  editor.edit(editPitch(second, 'add', { string: 6, fret: 0 }))
  editor.edit(editBeat(at, 'rhythm', { duration: 'Eighth', numerator: 3, denominator: 2, dots: 1 }))
  const other = noteAt(editor.current.score, second)
  expect(other.fret).toBe(0)
  expect(other.beat.duration).toBe(engine.model.Duration.Half)
  expect(noteAt(editor.current.score, at).beat).toMatchObject({ tupletNumerator: 3, tupletDenominator: 2, dots: 1 })
  expect(noteAt(editor.current.score, { ...at, beat: 1 }).beat.duration).toBe(engine.model.Duration.Quarter)
  expect(() => editor.edit(editPitch(second, 'add', { string: 6, fret: 1 }))).toThrow(/이미/)
  editor.edit(editBeat(second, 'dropVoice'))
  expect(editor.current.score.tracks[0].staves[0].bars[0].voices).toHaveLength(1)
  editor.undo()
  expect(noteAt(editor.current.score, second).realValue).toBe(40)
})

it('addresses the same voice after deleting and refilling a gap in front of it', () => {
  const editor = start()
  const second = { ...at, voice: 1 }, third = { ...at, voice: 2 }
  editor.edit(editBeat(at, 'voice', { duration: 'Half' }))
  editor.edit(editBeat(at, 'voice', { duration: 'Half' }))
  editor.edit(editPitch(third, 'add', { string: 6, fret: 0 }))
  editor.edit(editBeat(second, 'dropVoice'))
  expect(noteAt(editor.current.score, second)).toBeUndefined()
  editor.edit(editPitch(third, 'move', { string: 6, fret: 3 }))
  editor.edit(editBeat(at, 'voice', { duration: 'Quarter' }))
  editor.edit(editPitch(second, 'add', { string: 5, fret: 0 }))
  expect([at, second, third].map(pos => noteAt(editor.current.score, pos).realValue)).toEqual([64, 45, 43])
})

it('joins a repeated attack, rejects moving one end and restores both attacks on untie', () => {
  const editor = start()
  const count = played(editor).notes.length
  editor.edit(tieForward(at))
  expect(played(editor).notes).toHaveLength(count - 1)
  expect(() => editor.edit(editPitch(at, 'move', { string: 1, fret: 4 }))).toThrow(/붙임줄/)
  editor.edit(tieForward(at))
  expect(played(editor).notes).toHaveLength(count)
  editor.edit(setMark(at, 'SlideIn', '32'))
  editor.edit(setMark(at, 'SlideOut', '4'))
  expect(noteAt(editor.current.score, at)).toMatchObject({
    slideInType: engine.model.SlideInType.IntoFromAbove,
    slideOutType: engine.model.SlideOutType.OutDown,
  })
})
