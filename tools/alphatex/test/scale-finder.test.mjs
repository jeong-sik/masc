import assert from 'node:assert/strict'
import test from 'node:test'
import { checkedSections } from '../studio-sheet.mjs'
import { scaleOf, checkedHarmony } from '../studio-web/harmony.mjs'
import { steps } from '../studio-web/scale-formula.mjs'
import { findScales, fitScale, outsideScale, playableOctave, scaleCounts, scaleSteps } from '../studio-web/scale-finder.mjs'
import { numberedKeys } from '../studio-web/score-numbered.mjs'

const range = { startTick: 480, endTick: 960 }
const note = (pitch, tick = 480, duration = 120, channel = 0) => ({ pitch, tick, duration, channel })
const part = (...notes) => ({ channel: 0, notes })

test('counts overlapping pitches once per note, including a held attack and a chord, excluding drums and boundaries', () => {
  const first = part(note(60, 0, 481), note(60, 840), note(64), note(67),
    note(63, 0, 480), note(64, 960), note(61, 480, 0), note(38, 720, 120, 9))
  const other = part(note(66, 640), note(78, 880))
  const drums = { channel: 9, notes: [note(42)] }
  const solo = scaleCounts([first], range), tutti = scaleCounts([first, other, drums], range)
  const major = scaleOf({ tonic: 'C', scale: 'major' })
  assert.deepEqual([solo.total, solo.distinct, fitScale(solo, major).hits], [4, 3, 4])
  assert.deepEqual([tutti.total, tutti.distinct, fitScale(tutti, major).hits], [6, 4, 4])
  assert.deepEqual(outsideScale(tutti, major), [{ name: 'F#', count: 2 }])
  assert.equal(findScales(tutti, 'C', '')[0].hits, 6)
  assert.equal(findScales(tutti, 'C', 'major')[0].hits, 4)
  assert.ok(findScales(tutti, '', '리디안').some(item => item.scale.scale === 'lydian'))
  assert.equal(findScales(tutti, '', 'no such scale').length, 0)
})

test('offers roots that were not played, and distinguishes a silent bar from a perfect match', () => {
  const heard = scaleCounts([part(note(64), note(71))], range)
  const choices = findScales(heard, '', 'MAJOR')
  assert.ok(choices.some(s => s.scale.tonic === 'C' && s.scale.scale === 'major' && s.hits === 2))
  const silent = scaleCounts([], range)
  assert.deepEqual([silent.total, silent.distinct], [0, 0])
  const [row] = findScales(silent, 'G', 'major pentatonic')
  assert.deepEqual([row.total, row.hits], [0, 0])
  assert.deepEqual(scaleSteps(row.scale).gaps, [2, 2, 3, 2, 3])
})

test('preserves the section spelling in a twelve-root search without duplicating an enharmonic match', () => {
  const silent = scaleCounts([], range)
  for (const tonic of ['C#', 'Gb', 'G#', 'B#', 'Cb']) {
    const root = scaleOf({ tonic, scale: 'minor' }).notes[0]
    const choices = findScales(silent, '', 'minor pentatonic', root)
    assert.equal(choices.length, 12)
    const matching = choices.filter(({ scale }) => scale.notes[0].pc === root.pc)
    assert.deepEqual(matching.map(({ scale }) => scale.tonic), [tonic])
    assert.equal(findScales(silent, 'F', 'minor pentatonic', root)[0].scale.tonic, 'F')
  }
})

test('keeps minor mode letters and only plays a complete ascending octave inside the current tuning', () => {
  const mode = scaleOf({ tonic: 'E', scale: 'harmonic minor · 5' })
  assert.deepEqual(mode.notes.map(n => n.name), ['E', 'F', 'G#', 'A', 'B', 'C', 'D'])
  assert.deepEqual(scaleSteps(mode).gaps, [1, 3, 1, 2, 1, 2, 2])
  const strings = { tuning: [59, 54], frets: 17, capo: 2 }
  assert.deepEqual(playableOctave(mode, strings, 64), [64, 65, 68, 69, 71, 72, 74, 76])
  assert.equal(playableOctave(mode, { ...strings, frets: 8 }), null)
  const high = { tuning: [0], capo: 0, frets: 127 }
  assert.equal(playableOctave(mode, high, 127).at(-1), 124)
})

test('every choice of two or more pitch classes including the tonic survives Studio storage without changing Jianpu degree order', () => {
  const seen = new Set()
  for (let mask = 1; mask < 2 ** (steps.length - 1); mask++) {
    const selected = steps.filter((_, i) => !i || (mask & (1 << (i - 1))))
    const raw = { ...range, tonic: 'D', scale: selected.join(' '), chord: null }
    const [saved] = checkedSections(JSON.parse(JSON.stringify([raw])))
    assert.deepEqual(saved, raw)
    const intervals = scaleSteps(scaleOf(saved))
    assert.deepEqual(intervals.offsets, selected.map(name => steps.indexOf(name)))
    assert.equal(intervals.gaps.reduce((n, distance) => n + distance, 0), 12)
    seen.add(intervals.offsets.join(','))
  }
  assert.equal(seen.size, 2047)
  const key = numberedKeys({}, [{ ...range, tonic: 'D', scale: '1 b3 4 b7' }])
  assert.deepEqual([key(480).pitch(1, 62), key(480).pitch(7, 62), key(960).pitch(1, 60)], [62, 73, 60])
  for (const scale of ['1', '1  2', '1 3 2', '1 2 2', '1 7 8', '1 bA', '2 3', '1 5 ', ['1', '5']])
    assert.throws(() => checkedHarmony({ tonic: 'C', scale, chord: null }))
})
