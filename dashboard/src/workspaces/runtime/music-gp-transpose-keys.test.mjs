// @vitest-environment jsdom
import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { writtenBars } from '../../../../tools/alphatex/score-mix.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { concertSignature } from '../../../../tools/alphatex/studio-web/gp-concert-key.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { editPitch, noteAt } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { degreeSteps, intervalQualities, intervalSteps, planKeys, shiftedTonic } from '../../../../tools/alphatex/studio-web/gp-transpose-keys.mjs'
import { append, child, field, gpTree, one, textOf } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'
import { writtenHarmony } from '../../../../tools/alphatex/studio-web/gp-written-harmony.mjs'

const open = source => openGpArchive(source, { engine, zip })
const at = { track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }
const single = { first: 0, last: 0 }
const keys = score => score.tracks.map(track => track.staves[0].bars.map(bar => [bar.keySignature, bar.keySignatureType]))
const plan = ({ current }, span, step) => planKeys(current.tree, current.score, span, step)

function scoreWith(rows, second = false) {
  const bars = note => Array(rows.length).fill(':1 ' + note).join(' | ')
  const editor = open('\\track "Fretted" \\instrument 25 ' + bars('0.1') +
    (second ? ' \\track "B flat" \\staff {score} \\tuning piano \\instrument 0 ' + bars('c4') : ''))
  editor.edit((tree, score) => {
    for (const [bar, [key, minor = false]] of rows.entries()) {
      setMeasure({ ...at, bar }, { key, minor })(tree, score)
      append(one(tree.masters[bar], 'Key'), 'VendorData', 'keep-' + bar)
    }
    if (second) {
      const transpose = child(tree.row('Tracks', tree.order[1]), 'Transpose')
      field(transpose, 'Octave', -1)
      field(transpose, 'Chromatic', 10)
    }
  })
  return editor
}

it('distinguishes perfect and major families across compound intervals in both directions', () => {
  for (let number = 1; number <= 15; number++) {
    const options = number === 1 ? ['perfect', 'augmented']
      : [4, 5, 8, 11, 12, 15].includes(number) ? ['perfect', 'augmented', 'diminished']
        : ['major', 'minor', 'augmented', 'diminished']
    expect(intervalQualities(number)).toEqual(options)
    for (const quality of options) expect(intervalSteps({ number, quality, direction: 1 })).toBeGreaterThanOrEqual(0)
  }
  const cases = [
    [1, 'perfect', 0], [1, 'augmented', 1], [2, 'diminished', 0], [2, 'minor', 1],
    [3, 'major', 4], [4, 'augmented', 6], [5, 'diminished', 6], [6, 'minor', 8],
    [7, 'major', 11], [8, 'perfect', 12], [9, 'diminished', 12], [10, 'minor', 15],
    [11, 'perfect', 17], [12, 'augmented', 20], [13, 'major', 21], [14, 'minor', 22],
    [15, 'perfect', 24], [15, 'augmented', 25],
  ]
  for (const [number, quality, up] of cases) {
    expect(intervalSteps({ number, quality, direction: 1 })).toBe(up)
    expect(intervalSteps({ number, quality, direction: -1 })).toBe(up ? -up : 0)
  }
  for (const [number, quality, direction = 1] of [
    [0, 'perfect'], [16, 'major'], [3.5, 'minor'], [1, 'diminished'], [4, 'major'],
    [8, 'minor'], [10, 'perfect'], [3, 'unknown'], [5, 'perfect', 0], [5, 'perfect', '1'],
  ]) expect(() => intervalSteps({ number, quality, direction })).toThrow()
})

it('keeps octave spellings and accidental preferences while shifting chord roots and basses', () => {
  for (const [root, step, expected] of [
    ['Cb', 12, 'Cb'], ['B#', -24, 'B#'], ['C', 1, 'Db'], ['C', 6, 'F#'], ['Db', -2, 'B'],
    ['F#', 2, 'G#'], ['Gb', 2, 'Ab'], ['B#', 1, 'C#'], ['C', -127, 'F'], ['C', 127, 'G'],
  ]) expect(shiftedTonic(root, step)).toBe(expected)
  for (const name of ['Db7', 'G/B', 'A##', 'H', null]) expect(() => shiftedTonic(name, 2)).toThrow()
  for (const step of [1.5, NaN, -128, 128]) expect(() => shiftedTonic('Bb', step)).toThrow()
})

it('counts the sounding pitch as degree one, including default C, changed keys, natural minor and B sharp', () => {
  const editor = scoreWith([[0], [1], [0, true], [7], [-7]], true)
  const { tree } = editor.current
  const span = { first: 0, last: 4 }
  const up = degreeSteps(tree, span, { number: 3, direction: 1 })
  const down = degreeSteps(tree, span, { number: 3, direction: -1 })
  expect(up(62, { ...at, track: 1 })).toBe(3)
  expect(up(62, { ...at, track: 1, bar: 1 })).toBe(4)
  expect(up(69, { bar: 2 })).toBe(3)
  expect(down(60, at)).toBe(-3)
  expect(down(64, at)).toBe(-4)
  const next = degreeSteps(tree, span, { number: 2, direction: 1 })
  expect(next(67, { bar: 2 })).toBe(2)
  expect(next(60, { bar: 3 })).toBe(1)
  expect(next(59, { bar: 4 })).toBe(2)
  expect(degreeSteps(tree, span, { number: 10, direction: 1 })(71, at)).toBe(15)
  expect(degreeSteps(tree, span, { number: 15, direction: -1 })(69, { bar: 2 })).toBe(-24)
  const pos = { ...at, bar: 2, voice: 1, beat: 2 }
  expect(() => up(68, pos)).toThrow(/3마디 2성부 3번째 박.*68/)
  expect(() => next(66, at)).toThrow(/1마디/)
  expect(() => next(-1, at)).toThrow()
  expect(() => next(60, { bar: 5 })).toThrow()
  for (const [number, direction] of [[1, 1], [16, 1], [3, 0], [2, 2]])
    expect(() => degreeSteps(tree, span, { number, direction })).toThrow()
  // The composition assistant still lets inference speak when GP has default C.
  const bars = writtenBars(editor.current.score)
  const read = writtenHarmony(editor.current, at, bars)
  const keyAt = ({ tick, end }) => read({ startTick: tick, endTick: end }, tick)
  expect(keyAt(bars[0])).toBeNull()
  expect(keyAt(bars[1]).key).toMatchObject({ tonic: 'G', scale: 'major' })
  expect(keyAt(bars[2]).key).toMatchObject({ tonic: 'A', scale: 'minor' })
})

it('walks every GP major and natural minor scale across the octave in both directions', () => {
  const rows = Array.from({ length: 15 }, (_, i) => [[i - 7, false], [i - 7, true]]).flat()
  const { current } = scoreWith(rows)
  const all = { first: 0, last: rows.length - 1 }
  const up = degreeSteps(current.tree, all, { number: 2, direction: 1 })
  const down = degreeSteps(current.tree, all, { number: 2, direction: -1 })
  for (const [bar, [fifths, minor]] of rows.entries()) {
    const tonic = (minor ? 57 : 60) + fifths * 7
    const scale = minor ? [0, 2, 3, 5, 7, 8, 10, 12] : [0, 2, 4, 5, 7, 9, 11, 12]
    for (let i = 0; i < scale.length - 1; i++) {
      const pitch = tonic + scale[i], next = tonic + scale[i + 1]
      expect(pitch + up(pitch, { bar })).toBe(next)
      expect(next + down(next, { bar })).toBe(pitch)
    }
  }
})

it('moves selected concert keys with a note in one edit, reopens the written parts and restores MIDI outside', () => {
  const editor = scoreWith([[-1], [0], [-3, true], [3]], true)
  const original = editor.current, before = original.bytes.slice()
  const shift = plan(editor, { first: 1, last: 2 }, 2)
  expect(shift.count).toBe(2)
  const pos = { ...at, bar: 1 }
  const pitch = noteAt(original.score, pos).realValue
  expect(editor.current.bytes).toEqual(before)
  editor.edit((draft, score, ...context) => {
    const note = editPitch(pos, 'move', { string: 1, fret: 2 })(draft, score)
    const key = shift.change(draft, score, ...context)
    return next => { note?.(next); key(next) }
  })
  const saved = open(editor.current.bytes)
  expect(noteAt(saved.current.score, pos).realValue).toBe(pitch + 2)
  const expected = [
    [[-1, 0], [2, 0], [-1, 1], [3, 0]],
    [[1, 0], [4, 0], [1, 1], [5, 0]],
  ]
  expect(keys(saved.current.score)).toEqual(expected)
  expect(saved.current.tree.masters.map(master => concertSignature(master).key.tonic)).toEqual(['F', 'D', 'D', 'A'])
  expect(saved.current.tree.masters.map(master => textOf(one(master, 'Key'), 'VendorData')))
    .toEqual(['keep-0', 'keep-1', 'keep-2', 'keep-3'])
  const { bars, bytes } = saved.performance()
  const events = midiSourcePattern(importMidiSource(bytes)).events.filter(e => e.kind === 'meta' && e.type === 0x59)
  expect(events.map(e => [e.tick, ...e.data])).toEqual(bars.map(({ index, tick }) => {
    const [fifths, mode] = expected[0][index]
    return [tick, fifths & 0xff, mode]
  }))
  expect(original.bytes).toEqual(before)
  expect(noteAt(original.score, pos).realValue).toBe(pitch)
  editor.undo()
  expect(keys(editor.current.score)).toEqual(keys(original.score))
  expect(noteAt(editor.current.score, pos).realValue).toBe(pitch)
  editor.redo()
  expect(keys(editor.current.score)).toEqual(expected)
  expect(noteAt(editor.current.score, pos).realValue).toBe(pitch + 2)
})

it('preserves the key spelling on octaves and chooses valid enharmonic spellings after a semitone', () => {
  const editor = scoreWith([[0], [-1], [1], [-7], [7, true]])
  const all = { first: 0, last: 4 }
  expect(plan(editor, all, -24).count).toBe(0)
  expect(plan(editor, all, 12).count).toBe(0)
  const shift = plan(editor, all, 1)
  expect(shift.count).toBe(5)
  editor.edit(shift.change)
  const reopened = open(editor.current.bytes)
  expect(keys(reopened.current.score)).toEqual([[[-5, 0], [-6, 0], [-4, 0], [0, 0], [2, 1]]])
  expect(reopened.current.tree.masters.map(master => concertSignature(master).key.tonic))
    .toEqual(['Db', 'Gb', 'Ab', 'C', 'B'])
})

it('rejects absent, duplicate and malformed keys only in the requested span', () => {
  const { current } = scoreWith([[0], [1]])
  for (const corrupt of [
    key => key.remove(),
    key => key.parentNode.append(key.cloneNode(true)),
    key => append(key, 'Mode', 'Minor'),
    key => one(key, 'AccidentalCount').remove(),
    key => field(key, 'AccidentalCount', '1.0'),
    key => field(key, 'AccidentalCount', '8'),
    key => field(key, 'Mode', 'Dorian'),
  ]) {
    const tree = gpTree(current.tree.doc.cloneNode(true))
    corrupt(one(tree.masters[1], 'Key'))
    const both = { first: 0, last: 1 }
    expect(() => degreeSteps(tree, both, { number: 2, direction: -1 })).toThrow(/2마디/)
    expect(() => planKeys(tree, current.score, both, 2)).toThrow(/2마디/)
    expect(planKeys(tree, current.score, single, 2).count).toBe(1)
  }
  for (const [first, last] of [[-1, 1], [1, 0], [0, 2], [0, 0.5]]) {
    expect(() => planKeys(current.tree, current.score, { first, last }, 1)).toThrow()
  }
})

it('aborts stale writes and conflicting changes to selected or unselected keys without consuming redo', () => {
  const editor = scoreWith([[0], [1]], true)
  const old = plan(editor, single, 2)
  editor.edit(setMeasure(at, { key: 3 }))
  editor.undo()
  const current = editor.current
  expect(() => editor.edit(old.change)).toThrow()
  const currentPlan = plan(editor, single, 2)
  for (const bar of [0, 1]) {
    expect(() => editor.edit((draft, score) => {
      const verify = currentPlan.change(draft, score)
      field(one(draft.masters[bar], 'Key'), 'Mode', 'Minor')
      return verify
    })).toThrow(/조표/)
    expect(editor.current).toBe(current)
  }
  expect(() => editor.edit((draft, score) => {
    const verify = currentPlan.change(draft, score)
    return next => {
      next.score.tracks[1].staves[0].bars[0].keySignature = 0
      verify(next)
    }
  })).toThrow(/2번 트랙 1번 보표 1마디/)
  expect(editor.current).toBe(current)
  expect(editor.canRedo).toBe(true)
  editor.redo()
  expect(editor.current.score.tracks[0].staves[0].bars[0].keySignature).toBe(3)
})
