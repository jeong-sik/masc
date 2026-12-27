// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { ticksPerQuarter as quarter } from '../../../../tools/alphatex/score-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { performedBeat } from '../../../../tools/alphatex/studio-web/gp-beat-selection.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import { harmonySpans } from '../../../../tools/alphatex/studio-web/gp-harmony.mjs'
import { harmonyOf } from '../../../../tools/alphatex/studio-web/gp-harmony-edit.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { child, field, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { soundingBars } from '../../../../tools/alphatex/studio-web/gp-written-harmony.mjs'
import { composition, hearingAt } from '../../../../tools/alphatex/studio-web/harmony.mjs'

const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const second = { ...at, bar: 1 }
const open = (source, harmony) => openGpArchive(source, { engine, zip, harmony })
const guitar = body => open(String.raw`\track "Lead" \instrument 25 ` + body)
const reopen = editor => open(editor.current.bytes, harmonyOf(editor.current.tree))
const nameAt = (editor, pos, name) => editor.edit(setChord(pos, { name }))
const simile = (editor, pos, mark) => editor.edit((tree, score) => {
  field(gpPlace(tree, score, pos, 'bar').measure, 'SimileMark', mark)
})

function state(editor, pos = at) {
  const printed = writtenMusic(editor.current)
  return printed.state(pos, harmonySpans(harmonyOf(editor.current.tree), printed.bars))
}
const study = (editor, pos) => composition(state(editor, pos))

it('switches on the written offbeat, keeps the last symbol in that staff and distinguishes the slash bass', () => {
  const editor = guitar(':8 0.1 0.2 r r r r r r | :1 r')
  editor.edit(setMeasure(at, { key: -1, feel: 'Triplet8th' }))
  const offbeat = { ...at, beat: 1 }
  nameAt(editor, at, 'F/A')
  nameAt(editor, offbeat, 'Dm7')
  nameAt(editor, { ...at, beat: 4 }, 'G7')
  const saved = reopen(editor)
  const first = study(saved).current
  expect(first).toMatchObject({
    source: 'written', scaleSource: 'written', mixed: true, scale: { tonic: 'F', scale: 'major' },
    chord: { symbol: 'F/A', tonic: 'F', bass: 'A' }, sounding: { startTick: 0, endTick: quarter / 2 },
  })
  expect(first.chord.notes[0]).toMatchObject({ name: 'A', pc: 9 })
  expect(hearingAt(first, 70)).toMatchObject({ kind: 'tension', name: 'Bb', resolves: 'A' })
  expect(performedBeat(saved.performance({ part: 0 }), offbeat, 0).startTick).toBe(640)
  expect(study(saved, offbeat)).toMatchObject({ at: quarter / 2, current: { chord: { symbol: 'Dm7' } } })
  expect(study(saved, { ...at, beat: 3 }).current.chord.symbol).toBe('Dm7')
  expect(study(saved, { ...at, beat: 4 }).current.chord.symbol).toBe('G7')
  expect(study(saved).next.chord).toBeNull()
  const partial = { ...offbeat, anchor: 0, anchorBeat: 3 }
  expect(study(saved, partial).current.mixed).toBe(false)
  expect(study(saved, partial).destination).toBe(4 * quarter)
})

it('uses the GP chord and key of an otherwise silent next bar for the fretboard and style interval', () => {
  const editor = guitar(':1 0.1 | :1 r')
  editor.edit(setMeasure(second, { key: -1 }))
  nameAt(editor, second, 'F/A')
  const original = editor.current, bytes = original.bytes.slice()
  const before = engine.model.JsonConverter.scoreToJson(original.score)
  const { next, target, ideas, borrowed } = study(editor)
  expect(borrowed).toBe(false)
  expect(target).toBe(next)
  expect(next.classes.size).toBe(0)
  expect(next).toMatchObject({ source: 'written', chord: { tonic: 'F', bass: 'A' }, scaleSource: 'written' })
  expect(hearingAt(target, 65).kind).toBe('chord')
  expect(hearingAt(target, 70)).toMatchObject({ kind: 'tension', resolves: 'A' })
  // Jazz uses a ninth over F, not a ninth over the A bass.
  expect(ideas.find(idea => idea.kind === 'style').tone.pc).toBe(7)
  expect(editor.current).toBe(original)
  expect(editor.current.bytes).toEqual(bytes)
  expect(engine.model.JsonConverter.scoreToJson(original.score)).toEqual(before)
  editor.undo()
  expect(study(editor).next).toMatchObject({ chord: null, source: 'none', scaleSource: 'written' })
  editor.redo()
  expect(study(reopen(editor)).target.chord.symbol).toBe('F/A')
})

it('keeps a chord in the second half of the following bar out of the first-beat suggestion', () => {
  const editor = guitar(':1 r | :2 r r')
  nameAt(editor, { ...second, beat: 1 }, 'C7')
  const { next, ideas } = study(editor)
  expect(next.chord).toBeNull()
  expect(next.sounding).toEqual({ startTick: 4 * quarter, endTick: 6 * quarter })
  expect(ideas).toHaveLength(0)
  const later = study(editor, { ...second, beat: 1 })
  expect(later.current.chord.symbol).toBe('C7')
  expect(later.current.sounding).toEqual({ startTick: 6 * quarter, endTick: 8 * quarter })
})

it('keeps Studio overrides separate and lets an unspecified section chord follow the written diagram', () => {
  const editor = guitar(':1 r | :1 r')
  nameAt(editor, second, 'F/A')
  editor.edit(setMeasure(second, { key: -1 }))
  const original = editor.current.bytes
  const override = { tonic: 'D', scale: 'minor', chord: 'Dm7' }
  editor.setHarmony({ first: 1, last: 1 }, override)
  expect(editor.current.bytes).toBe(original)
  const { next } = study(reopen(editor))
  expect(next).toMatchObject({
    source: 'given', scaleSource: 'given', chord: { symbol: 'Dm7' }, scale: { tonic: 'D', scale: 'minor' },
    written: { key: { tonic: 'F', scale: 'major' }, chord: { symbol: 'F/A' } },
  })
  expect(next.written.notices.some(text => text.includes('Studio') && text.includes('F/A'))).toBe(true)
  expect(study(open(original)).next.source).toBe('written')
  editor.setHarmony({ first: 1, last: 1 }, { ...override, chord: null })
  expect(study(editor).next).toMatchObject({ source: 'written', scaleSource: 'given', chord: { symbol: 'F/A' } })
  editor.undo()
  expect(study(editor).next.chord.symbol).toBe('Dm7')
})

it('keeps inference with default C, shows a conflicting symbol, and reports unknown diagram names', () => {
  const editor = guitar(':1 (2.1 3.2 2.3) | :1 r')
  const inferred = study(editor).current
  expect(inferred).toMatchObject({ source: 'held', chord: { symbol: 'D' }, scaleSource: 'candidate',
    scale: { tonic: 'D', scale: 'major' } })
  editor.edit(setMeasure(at, { key: 0, minor: false }))
  nameAt(editor, at, 'Glass study')
  const unknown = study(reopen(editor)).current
  expect(unknown.source).toBe('held')
  expect(unknown.scale.tonic).toBe('D')
  expect(unknown.written.notices.some(text => text.includes('Glass study'))).toBe(true)
  nameAt(editor, at, 'F')
  const marked = study(editor).current
  expect(marked.chord.symbol).toBe('F')
  expect(marked.source).toBe('written')
  expect(marked.written.notices.some(text => text.includes('동시에'))).toBe(true)
  editor.edit(setMeasure(at, { minor: true }))
  editor.edit(setMeasure(second, { key: -2, minor: true }))
  const saved = study(reopen(editor))
  expect(saved.current.scale).toMatchObject({ tonic: 'A', scale: 'minor' })
  expect(saved.next).toMatchObject({ scaleSource: 'written', scale: { tonic: 'G', scale: 'minor' }, chord: null })
  expect(saved.borrowed).toBe(false)
  expect(saved.ideas[0].tone.kind).toBe('scale')
})

it('uses unambiguous symbols from another track but keeps local voices distinct when they disagree', () => {
  const editor = guitar(String.raw`\voice :1 r \voice :1 r
    \track "Second" \instrument 25 :1 r
    \track "Third" \instrument 25 :1 r`)
  nameAt(editor, { ...at, track: 1 }, 'B♭/D')
  const foreign = study(editor).current
  expect(foreign).toMatchObject({ source: 'written', chord: { symbol: 'Bb/D', tonic: 'Bb', bass: 'D' } })
  expect(foreign.written.notices.some(text => text.includes('2번 트랙'))).toBe(true)
  nameAt(editor, { ...at, track: 2 }, 'G7')
  const ambiguous = study(editor).current
  expect(ambiguous.chord).toBeNull()
  expect(ambiguous.written.notices.some(text => text.includes('G7') && text.includes('Bb/D'))).toBe(true)
  nameAt(editor, at, 'Em')
  nameAt(editor, { ...at, voice: 1 }, 'F')
  const saved = reopen(editor)
  expect(study(saved).current.chord.symbol).toBe('Em')
  expect(study(saved, { ...at, voice: 1 }).current.chord.symbol).toBe('F')
  expect(study(saved, { ...at, track: 2 }).current.chord.symbol).toBe('G7')
  expect(study(saved).current.written.notices.length).toBeGreaterThan(0)
})

it('reads a transposing part in concert pitch without shifting an already sounding diagram twice', () => {
  const editor = guitar(':1 r | :1 r')
  editor.edit(tree => {
    const transpose = child(tree.row('Tracks', tree.order[0]), 'Transpose')
    field(transpose, 'Octave', -1)
    field(transpose, 'Chromatic', 10)
  })
  editor.edit(setMeasure(at, { key: -2, minor: true }))
  nameAt(editor, at, 'Gm/Bb')
  const saved = reopen(editor)
  const staff = saved.current.score.tracks[0].staves[0]
  expect(staff.displayTranspositionPitch).toBe(-2)
  expect(staff.bars[0].keySignature).not.toBe(-2)
  const first = study(saved).current
  expect(first.scale).toMatchObject({ tonic: 'G', scale: 'minor' })
  expect(first.chord).toMatchObject({ tonic: 'G', bass: 'Bb' })
  expect(hearingAt(first, 70).kind).toBe('chord')
  expect(study(saved).next.scaleSource).toBe('none')
})

it('resolves chained repeats inside each staff and keeps the key of the destination', () => {
  const editor = guitar(':1 0.1 | :1 2.1 | :1 3.1 | :1 4.1 | :1 5.1')
  nameAt(editor, at, 'F')
  nameAt(editor, second, 'G')
  simile(editor, { ...at, bar: 2 }, 'FirstOfDouble')
  simile(editor, { ...at, bar: 3 }, 'SecondOfDouble')
  simile(editor, { ...at, bar: 4 }, 'Simple')
  editor.edit(setMeasure({ ...at, bar: 4 }, { key: -3, minor: true }))
  const saved = reopen(editor)
  const staff = saved.current.score.tracks[0].staves[0]
  expect(soundingBars(staff).map(bar => bar.index)).toEqual([0, 1, 0, 1, 1])
  const { next } = study(saved, { ...at, bar: 3 })
  expect(next.chord.symbol).toBe('G')
  expect(next.scale).toMatchObject({ tonic: 'C', scale: 'minor' })
  expect(next.classes).toEqual(new Set([6]))
  expect(staff.bars[4].voices[0].beats[0].notes[0].fret).toBe(5)
})

it('rejects unmatched or incompatible repeat references without rewriting the score', () => {
  for (const [bar, sign, mismatch] of [[0, 'Simple'], [2, 'FirstOfDouble'], [2, 'SecondOfDouble'], [1, 'Simple', true]]) {
    const editor = guitar(':1 r | :1 r | :1 r')
    if (mismatch) editor.edit(setMeasure(second, { numerator: 3 }))
    simile(editor, { ...at, bar }, sign)
    const saved = reopen(editor), bytes = saved.current.bytes.slice()
    expect(() => study(saved)).toThrow(new RegExp(bar + 1 + '마디'))
    expect(saved.current.bytes).toEqual(bytes)
    expect(saved.canUndo).toBe(false)
  }
})

it('reserves the next written downbeat after a shortened final selection without changing ordinary Studio ranges', () => {
  const editor = guitar(':4 0.1 1.1 2.1 r')
  const selected = state(editor, { ...at, anchor: 0, anchorBeat: 1 })
  expect(selected.range.endTick).toBe(2 * quarter)
  expect(composition(selected).destination).toBe(4 * quarter)
  const { nextTick, writtenHarmony, ...ordinary } = selected
  expect(nextTick).toBe(selected.editRange.endTick)
  expect(writtenHarmony).toBeTypeOf('function')
  expect(composition(ordinary).destination).toBe(selected.range.endTick)
})
