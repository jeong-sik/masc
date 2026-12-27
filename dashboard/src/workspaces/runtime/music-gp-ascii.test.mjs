import { expect, it } from 'vitest'
import * as engine from '@coderline/alphatab'
import { exportAsciiTab, importAsciiTab, inspectAsciiTab } from '../../../../tools/alphatex/studio-web/ascii-tab.mjs'
import { tunings } from '../../../../tools/alphatex/studio-sheet.mjs'
import { scorePerformance } from '../../../../tools/alphatex/score-performance.mjs'
import { midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const settings = { engine, title: 'Single notes', tuning: tunings.Guitar, capo: 0, program: 25,
  duration: 4, numerator: 4, denominator: 4, tempo: 120, columns: 0 }
const open = (text, changes = {}) => importAsciiTab(text, { ...settings, ...changes })
const guitar = ['e', 'B', 'G', 'D', 'A', 'E']
function system(rows, labels = guitar) {
  const blank = rows[0].replace(/[^|]/gu, '-')
  return labels.map((label, i) => label + '|' + (rows[i] ?? blank) + '|').join('\n')
}
const staff = score => score.tracks[0].staves[0]
const beats = (score, bar = 0) => staff(score).bars[bar].voices[0].beats
const heard = score => {
  const { midi } = scorePerformance(engine, { score, settings: new engine.Settings() })
  return midiSourcePattern(midi).notes.map(note => [note.start, note.pitch]).sort(([ta, a], [tb, b]) => ta - tb || a - b)
}
const reload = bytes => engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
function notation(text) {
  const reader = new engine.importer.AlphaTexImporter()
  reader.initFromString(text, new engine.Settings())
  return reader.readScore()
}
function rejection(run) {
  try { run() } catch (error) { return error.cause }
  throw new Error('Expected an invalid TAB to be rejected')
}

it('treats a right-aligned second fret as a chord at fret 10, retains a blank bar, and plays the GP copy', () => {
  const line = '--10-----0----0--0-|-----'
  const second = '---8'.padEnd(line.indexOf('|'), '-') + '|-----'
  const source = '\uFEFFVerse\r\n' + system([line, second]).replaceAll('\n', '\r\n')
  const fields = inspectAsciiTab(source)
  expect(fields).toMatchObject({ labels: guitar, strings: 6, notes: 5, bars: 2, timed: false, tuning: null, tempo: null })
  expect(fields.warnings.length).toBeGreaterThan(0)
  const { bytes, warnings } = open(source)
  const score = reload(bytes)
  expect(warnings.length).toBeGreaterThan(fields.warnings.length)
  expect(beats(score)[0].notes.map(n => [n.string, n.fret]).sort()).toEqual([[5, 8], [6, 10]])
  expect(beats(score, 1)[0].isFullBarRest).toBe(true)
  expect(heard(score)).toEqual([[0, 67], [0, 74], [960, 64], [1920, 64], [2880, 64]])
})

it('rejects an incomplete measure without the chosen grid and recovers its rests, chord and capo with the grid', () => {
  const source = system(['10----0-----', '8-----------'])
  const fields = inspectAsciiTab(source)
  expect(fields.notes).toBe(3)
  expect(rejection(() => open(source))).toEqual({ kind: 'duration', bar: 1, total: 1920, expected: 3840 })
  const { score } = open(source, { columns: 3, capo: 2 })
  expect(staff(score).capo).toBe(2)
  expect(beats(score).map(beat => beat.isRest)).toEqual([false, true, false, true])
  expect(heard(score)).toEqual([[0, 69], [0, 76], [1920, 66]])
})

it('restores the marked frets, ties, changing meter, tempo and exact triplets from the exported text alone', () => {
  const labels = ['D', 'A', 'G', 'D', 'A', 'D']
  const source = [
    '# Title: Open strings', '# Tuning: D4 A3 G3 D3 A2 D2', '# Program: 25', '# Capo: 2',
    '# Meter: 4/4', '# Tempo: 84', '# Rhythm: 4 4. 8 4 | R',
    system(['10M-L---0.>-0~--|----', '0---------------|----'], labels), '',
    '# Meter: 3/4', '# Tempo: 92', '# Rhythm: 8*3:2 8*3:2 8*3:2 2',
    system(['0W--0---0---0x--'], labels),
  ].join('\n')
  const { score } = importAsciiTab(source, { engine })
  const before = engine.model.JsonConverter.scoreToJson(score)
  const file = exportAsciiTab(score, { track: 0, barsPerLine: 1 })
  expect(engine.model.JsonConverter.scoreToJson(score)).toEqual(before)
  expect(inspectAsciiTab(file.text)).toMatchObject({
    timed: true, tuning: tunings.DADGAD, capo: 2, program: 25, bars: 3, tempo: 84, numerator: 4, denominator: 4,
  })
  const copy = reload(importAsciiTab(file.text, { engine }).bytes)
  expect(copy.title).toBe('Open strings')
  const [chord, tied, short, vibrato] = beats(copy)
  const high = chord.notes.find(n => n.string === 6)
  expect(high).toMatchObject({ fret: 10, realValue: 74, isPalmMute: true })
  expect(tied.notes[0].tieOrigin).toBe(high)
  expect(tied.dots).toBe(1)
  expect(short.notes[0]).toMatchObject({ isStaccato: true, accentuated: engine.model.AccentuationType.Normal })
  expect(vibrato.notes[0].vibrato).toBe(engine.model.VibratoType.Slight)
  expect(beats(copy, 1)[0].isFullBarRest).toBe(true)
  expect(copy.masterBars[2].timeSignatureNumerator).toBe(3)
  expect(copy.masterBars[2].tempoAutomations[0].value).toBe(92)
  expect(beats(copy, 2).map(beat => [beat.displayStart, beat.displayDuration]))
    .toEqual([[0, 320], [320, 320], [640, 320], [960, 1920]])
  expect(beats(copy, 2)[0].notes[0].vibrato).toBe(engine.model.VibratoType.Wide)
  expect(beats(copy, 2)[3].notes[0].isDead).toBe(true)
})

it('exports just the selected bass and warns about written repeats without expanding them', () => {
  const score = notation('\\track "Guitar" \\instrument 25 :4 0.1 r r r | 0.1 r r r ' +
    '\\track "Bass" \\instrument 33 :4 12.4 r r r | 0.4 r r r')
  const plain = exportAsciiTab(score, { track: 1 })
  score.masterBars[0].isRepeatStart = true
  score.masterBars[1].repeatCount = 2
  const { text, warnings } = exportAsciiTab(score, { track: 1 })
  expect(warnings.length).toBeGreaterThan(plain.warnings.length)
  const summary = inspectAsciiTab(text)
  expect(summary).toMatchObject({ bars: 2, program: 33, tuning: tunings.Bass, notes: 2, timed: true })
  const { score: reopened } = importAsciiTab(text, { engine })
  expect(reopened.tracks).toHaveLength(1)
  expect(reopened.tracks[0].playbackInfo.program).toBe(33)
  expect(heard(reopened)).toEqual([[0, 40], [3840, 28]])
})

it('checks the string name against the chosen open pitch, including octave and enharmonic spellings', () => {
  const lowered = system(['---', '---', '---', '---', '---', '0--'], ['e', 'B', 'G', 'D', 'A', 'D'])
  expect(() => open(lowered, { numerator: 1 })).toThrow()
  const { score } = open(lowered, { numerator: 1, tuning: tunings['Drop D'] })
  expect(heard(score)).toEqual([[0, 38]])
  const sharp = system(['2--'], ['Gb4', ' B3', ' G3', ' D3', ' A2', ' E2'])
  const pitches = [66, 59, 55, 50, 45, 40]
  expect(inspectAsciiTab(sharp).tuning).toEqual(pitches)
  expect(() => open(sharp, { numerator: 1, tuning: [54, ...pitches.slice(1)] })).toThrow()
  expect(heard(open(sharp, { numerator: 1, tuning: pitches }).score)).toEqual([[0, 68]])
})

it('rejects an unreadable technique with the row, measure and column before writing GP', () => {
  const text = system(['0--0--0--0--|---7h9----'])
  expect(rejection(() => inspectAsciiTab(text))).toEqual({ kind: 'symbol', line: 1, bar: 2, column: 5 })
})

it.each([
  [system(['-10-', '--12']), { numerator: 1 }],
  [system(['10--']), { columns: 1 }],
  [system(['1-0---']), { columns: 3, numerator: 2 }],
  [system(['0-', '---']), { numerator: 1 }],
  [system(['L--']), { numerator: 1 }],
  [system(['70--']), { numerator: 1 }],
  [system(['00--']), { numerator: 1 }],
  [system(['0--0--']), { numerator: 1 }],
  ['# Rhythm: 4 4 4 4\n' + system(['0--']), {}],
  ['# Rhythm: R\n' + system(['0--']), {}],
  ['# Rhythm 4 4 4 4\n' + system(['0--0--0--0--']), {}],
  [system(['---']), { columns: 1, numerator: 3, denominator: 8 }],
  [system(['---------']), { columns: 3 }],
  [system(['0--0--0--0--']), { tempo: 0 }],
  [system(['0--0--0--0--']), { denominator: 3 }],
  [system(['0--0--0--0--']), { duration: undefined }],
])('rejects ambiguous positions, impossible frets or inexact lengths for case %#', (text, options) => {
  expect(() => open(text, options)).toThrow()
})

it('carries the last tempo of a measure forward and never replaces a simile with silence', () => {
  const score = notation('\\tempo 96 \\track "Lead" \\instrument 25 :4 0.1 r r r | r r r r')
  score.masterBars[0].tempoAutomations.push(engine.model.Automation.buildTempoAutomation(false, 0.5, 88, 2))
  const { text, warnings } = exportAsciiTab(score, { track: 0 })
  const { score: copy } = importAsciiTab(text, { engine })
  expect(copy.tempo).toBe(96)
  expect(copy.masterBars[1].tempoAutomations[0].value).toBe(88)
  expect(warnings.length).toBeGreaterThan(1)
  staff(score).bars[1].simileMark = engine.model.SimileMark.Simple
  expect(() => exportAsciiTab(score, { track: 0 })).toThrow()
})

it('does not flatten independent voices, percussion or a displaced fret returned by the GP reader', () => {
  const voices = notation('\\voice 5.2.1 \\voice 0.1.4 r r r')
  expect(() => exportAsciiTab(voices, { track: 0 })).toThrow()
  const drums = notation('\\instrument percussion :1 38')
  expect(() => exportAsciiTab(drums, { track: 0 })).toThrow()
  const altered = { ...engine, importer: { ScoreLoader: {
    loadScoreFromBytes(bytes) {
      const score = reload(bytes)
      beats(score)[0].notes[0].fret++
      return score
    },
  } } }
  const source = system(['0--0--0--0--'])
  expect(() => open(source, { engine: altered })).toThrow()
  expect(heard(open(source).score)).toHaveLength(4)
})
