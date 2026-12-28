import assert from 'node:assert/strict'
import test from 'node:test'
import * as engine from '@coderline/alphatab'
import { midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { readPowerTab } from '../powertab-reader.mjs'
import { powerTabScore } from '../powertab-score.mjs'
import { playScore } from '../score-midi.mjs'
import { powerTabFixture } from './powertab-fixture.mjs'

const bar = (position = 0, changes = {}) => ({
  position, numerator: 4, denominator: 4, repeatStart: false, repeatCount: 0,
  keySignature: 0, minor: false, section: null, ...changes,
})
const note = (string = 0, fret = 0, flags = {}) => ({ string, fret, tie: false, ...flags })
const beat = (position, duration, notes = [], changes = {}) => ({
  position, duration, notes, rest: notes.length === 0, dots: 0, tuplet: null, ...changes,
})
const staff = (first, second = [], strings = 6) => ({ strings, voices: [first, second] })
const instrument = (number = 0, extra = {}) => ({
  number, name: 'Part ' + number, program: 25, volume: 104, pan: 64,
  tuning: [64, 59, 55, 50, 45, 40], capo: 0, notationOffset: 12, ...extra,
})
const source = (kind, systems = [], guitars = []) => ({ kind, systems, guitars, tempos: [], guitarIns: [] })
const song = (guitar, bass = source('bass')) => ({
  kind: 'song', title: 'Test', subtitle: 'Score', artist: 'Player', author: 'Writer',
  copyright: 'Example', notes: 'Text', warnings: [], scores: [guitar, bass],
})
const solo = (beats, second) => song(source('guitar', [{ bars: [bar()], staves: [staff(beats, second)] }], [instrument()]))
const convert = doc => powerTabScore(engine, doc)
const notesOf = midi => midiSourcePattern(midi).notes.map(n => [n.track, n.start, n.pitch, n.duration])
  .sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2])

test('merges guitar and bass by measure even when their system breaks differ and repeats both parts', () => {
  const start = { repeatStart: true, section: { letter: 'A', description: 'Study' } }
  const end = { numerator: 3, keySignature: -2, minor: true, repeatCount: 2 }
  const guitar = source('guitar', [{
    bars: [bar(0, start), bar(26, end)],
    staves: [staff([
      beat(2, 4, [note(), note(5, 3)]), beat(7, 4, [note(0, 0, { tie: true })]),
      beat(17, 2), beat(29, 2, [note(5, 2)], { dots: 1 }),
    ], [beat(2, 2, [note(3)]), beat(17, 2)])],
  }], [instrument(0, { name: '기타', capo: 2, pan: 48 })])
  guitar.tempos.push({ system: 0, position: 0, bpm: 120 }, { system: 0, position: 7, bpm: 90, description: 'Slow' })
  const bass = source('bass', [
    { bars: [bar(0, start)], staves: [staff([beat(1, 1)], [], 4)] },
    { bars: [bar(0, end)], staves: [staff([beat(8, 2, [note(3)], { dots: 1 })], [], 4)] },
  ], [instrument(0, { name: 'Bass', program: 33, tuning: [43, 38, 33, 28] })])
  const doc = song(guitar, bass), before = structuredClone(doc)
  const { bytes, score } = convert(doc)
  const played = playScore(bytes)
  assert.deepEqual(doc, before)
  assert.deepEqual([score.title, score.subTitle, score.artist, score.copyright, score.notices],
    [doc.title, doc.subtitle, doc.artist, doc.copyright, doc.notes])
  assert.deepEqual(played.score.tracks.map(t => t.name), ['기타', 'Bass'])
  assert.deepEqual(played.score.tracks.map(t => t.systemsLayout), [[2], [1, 1]])
  const [a, b] = played.score.tracks
  assert.equal(a.staves[0].capo, 2)
  assert.deepEqual(b.staves[0].tuning, bass.guitars[0].tuning)
  assert.equal(b.staves[0].bars[0].clef, engine.model.Clef.F4)
  assert.equal(b.playbackInfo.program, 33)
  assert.equal(a.playbackInfo.volume, 13)
  assert.equal(a.playbackInfo.balance, 6)
  const [first, second] = a.staves[0].bars
  assert.equal(first.voices.length, 2)
  assert.deepEqual(first.voices[0].beats[0].notes.map(n => [n.string, n.fret, n.realValue]).sort(),
    [[1, 3, 45], [6, 0, 66]])
  const continuation = first.voices[0].beats[1].notes[0]
  assert.equal(continuation.tieOrigin.string, 6)
  assert.equal(continuation.displayValueWithoutBend, 78)
  assert.equal(second.keySignature, -2)
  assert.equal(second.keySignatureType, engine.model.KeySignatureType.Minor)
  assert.equal(played.score.masterBars[0].section.text, 'Study')
  assert.equal(played.score.masterBars[0].tempoAutomations[1].text, 'Slow')
  assert.deepEqual(played.bars.map(b => [b.index, b.tick, b.end]),
    [[0, 0, 3840], [1, 3840, 6720], [0, 6720, 10560], [1, 10560, 13440]])
  assert.deepEqual(notesOf(played.midi), [
    [0, 0, 45, 960], [0, 0, 52, 1920], [0, 0, 66, 1920], [0, 3840, 44, 2880],
    [0, 6720, 45, 960], [0, 6720, 52, 1920], [0, 6720, 66, 1920], [0, 10560, 44, 2880],
    [1, 3840, 28, 2880], [1, 10560, 28, 2880],
  ])
  assert.deepEqual(midiSourcePattern(played.midi).events.map(tempoEvent).filter(Boolean).map(t => [t.tick, t.micros]),
    [[0, 500000], [960, 666667], [6720, 500000], [7680, 666667]])
})

test('uses dotted values, triplets and sounding rests independently of column spacing', () => {
  const tuplets = ['start', 'middle', 'end'].map((group, i) =>
    beat([1, 11, 18][i], 8, [note(0, i)], { tuplet: { actual: 3, normal: 2, group } }))
  const doc = solo([...tuplets, beat(30, 2, [], { dots: 1 })])
  const { bytes } = convert(doc), { midi, score } = playScore(bytes)
  assert.deepEqual(notesOf(midi), [[0, 0, 64, 320], [0, 320, 65, 320], [0, 640, 66, 320]])
  const beats = score.tracks[0].staves[0].bars[0].voices[0].beats
  assert.ok(beats.slice(0, 3).every(b => b.tupletNumerator === 3 && b.tupletDenominator === 2))
  assert.equal(beats[3].dots, 1)
  assert.equal(beats[3].isRest, true)
})

test('converts synthetic PTB bytes for guitar, bass and a lesson without altering the source', () => {
  for (const [options, expected] of [
    [{}, [[0, 0, 64, 960]]],
    [{ guitar: false, bass: true }, [[0, 0, 43, 960]]],
    [{ guitar: { capo: 1 }, bass: true }, [[0, 0, 65, 960], [1, 0, 43, 960]]],
    [{ lesson: true }, [[0, 0, 64, 960]]],
  ]) {
    const input = powerTabFixture(options), before = input.slice()
    const doc = readPowerTab(input), { bytes, warnings } = convert(doc)
    assert.deepEqual(input, before)
    const { midi, score } = playScore(bytes)
    assert.deepEqual(notesOf(midi), expected)
    assert.equal(score.title, 'Test')
    assert.equal(score.music, 'Author')
    assert.equal(score.notices, 'Memo')
    assert.equal(score.tempo, 120)
    assert.equal(score.tracks[0].staves[0].tuningName, 'Custom')
    assert.ok(doc.warnings.every(message => warnings.includes(message)))
    if (options.lesson) assert.equal(score.subTitle, 'Study')
  }
})

test('reads custom tuning, ties and a second voice from a repeated PTB system', () => {
  const input = powerTabFixture({ guitar: {
    tuning: [65, 59, 55, 50, 45, 39], offsetByte: 1, capo: 2,
    systems: [{
      first: { type: 0x60 }, end: 0x82,
      upper: [{ at: 0, duration: 2, notes: [{ packed: 2 }] },
        { at: 9, duration: 2, notes: [{ packed: 2, flags: 1 }] }],
      lower: [{ at: 0, duration: 1, notes: [{ packed: 0xa1 }] }],
    }],
  } })
  const { midi, score } = playScore(convert(readPowerTab(input)).bytes)
  assert.equal(score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].displayValueWithoutBend, 69)
  assert.deepEqual(notesOf(midi), [[0, 0, 42, 3840], [0, 0, 69, 3840], [0, 3840, 42, 3840], [0, 3840, 69, 3840]])
})

test('distinguishes a pickup from omitted rests only after an explicit choice and keeps a mid-pickup tempo', () => {
  const guitar = source('guitar', [{
    bars: [bar(), bar(15)],
    staves: [staff([beat(2, 8, [note()]), beat(9, 8, [note(1)]), beat(16, 1, [note(5)])])],
  }], [instrument()])
  guitar.tempos.push({ system: 0, position: 9, bpm: 80 })
  const bass = source('bass', [{ bars: [bar(), bar(3)], staves: [staff([beat(5, 1, [note(3)])], [], 4)] }],
    [instrument(0, { program: 33, tuning: [43, 38, 33, 28] })])
  const doc = song(guitar, bass), before = structuredClone(doc)
  assert.throws(() => convert(doc), { code: 'PTB_FIRST_BAR', usedTicks: 960, fullTicks: 3840 })
  assert.throws(() => powerTabScore(engine, doc, { firstBar: 'guess' }))
  for (const [firstBar, tick] of [['pickup', 960], ['full', 3840]]) {
    const { bytes, warnings } = powerTabScore(engine, doc, { firstBar })
    const { midi, score, bars } = playScore(bytes)
    assert.ok(warnings.some(w => w.includes('1마디')))
    assert.equal(score.masterBars[0].isAnacrusis, firstBar === 'pickup')
    assert.equal(score.masterBars[0].tempoAutomations[1].ratioPosition, 1 / 8)
    assert.equal(bars[1].tick, tick)
    assert.equal(score.tracks[1].staves[0].bars[0].calculateDuration(), tick)
    assert.deepEqual(notesOf(midi), [[0, 0, 64, 480], [0, 480, 59, 480], [0, tick, 40, 3840], [1, tick, 28, 3840]])
    assert.deepEqual(midiSourcePattern(midi).events.map(tempoEvent).filter(Boolean).map(t => [t.tick, t.micros]),
      [[0, 500000], [480, 750000]])
  }
  assert.deepEqual(doc, before)
})

test('assigns multiple instruments by number, retains a change across systems and aligns a late second voice', () => {
  const guitar = source('guitar', [
    { bars: [bar()], staves: [staff([beat(0, 2, [note()]), beat(8, 2, [note(5)])], [beat(8, 2, [note(1)])])] },
    { bars: [bar()], staves: [{ ...staff([beat(0, 1, [note()])]), clef: 'bass' }] },
  ], [instrument(3, { program: 28, capo: 1 }), instrument(1)])
  guitar.guitarIns.push({ system: 0, staff: 0, position: 0, mask: 10 },
    { system: 0, staff: 0, position: 8, mask: 8 }, { system: 1, staff: 0, position: 0, mask: 0 })
  const doc = song(guitar)
  const played = playScore(convert(doc).bytes)
  assert.deepEqual(notesOf(played.midi), [
    [0, 0, 65, 1920], [0, 1920, 41, 1920], [0, 1920, 60, 1920], [0, 3840, 65, 3840], [1, 0, 64, 1920],
  ])
  const [first, second] = played.score.tracks.map(t => t.staves[0].bars)
  assert.equal(first[0].voices[1].beats[0].isRest, true)
  assert.equal(first[1].clef, engine.model.Clef.F4)
  assert.equal(second[1].voices[0].beats[0].isFullBarRest, true)
})

test('retains playable techniques and surfaces untransferred symbols and channel rounding', () => {
  const doc = solo([beat(1, 4, [note(0, 1, { hammer: true })]),
    beat(6, 4, [note(0, 3, { pullOff: true })], { palmMute: true }),
    beat(9, 4, [note(0, 2, { ghost: true, bend: { type: 0, pitch: 2 } })], { staccato: true }),
    beat(15, 4, [note(2, 12, { harmonic: true }), note(5, 25, { dead: true })], { letRing: true })])
  doc.scores[0].guitars[0].volume = 97
  doc.lyrics = 'Text only'
  doc.warnings.push('Original mark')
  const { score, warnings } = convert(doc)
  for (const fragment of ['Original mark', '벤드', '24프렛', '가사', '음량'])
    assert.ok(warnings.some(w => w.includes(fragment)))
  assert.ok(score.notices.includes(doc.lyrics))
  const [one, two, three, four] = score.tracks[0].staves[0].bars[0].voices[0].beats
  assert.equal(one.notes[0].hammerPullDestination, two.notes[0])
  assert.equal(two.notes[0].hammerPullDestination, three.notes[0])
  assert.ok(two.notes[0].isPalmMute && three.notes[0].isGhost && three.notes[0].isStaccato)
  assert.ok(four.notes.some(n => n.realValue === 67 && n.harmonicType === engine.model.HarmonicType.Natural))
  assert.ok(four.notes.some(n => n.isDead && n.fret === 25))
})

test('keeps slide direction on entry and exit and a linked slide across a system boundary', () => {
  const first = note(0, 3, { slide: { into: 1, out: 1, steps: 2 } })
  const last = note(0, 5, { slide: { into: 3, out: 3, steps: -1 } })
  const doc = song(source('guitar', [first, last].map(n =>
    ({ bars: [bar()], staves: [staff([beat(1, 1, [n])])] })), [instrument()]))
  const { score, warnings } = convert(doc)
  const [a, b] = score.tracks[0].staves[0].bars.map(row => row.voices[0].beats[0].notes[0])
  assert.equal(a.slideInType, engine.model.SlideInType.IntoFromBelow)
  assert.equal(a.slideTarget, b)
  assert.equal(b.slideOutType, engine.model.SlideOutType.OutDown)
  assert.ok(warnings.some(w => w.includes('슬라이드')))
})

test('fills an empty middle measure and a short later voice without moving the following bar', () => {
  const doc = song(source('guitar', [{
    bars: [bar(), bar(7), bar(14), bar(20)], staves: [
      staff([beat(2, 1, [note(1)]), beat(15, 4, [note(2)]), beat(21, 1, [note(4)])]),
    ],
  }], [instrument()]))
  const { bytes, warnings } = convert(doc), { score, midi } = playScore(bytes)
  const bars = score.tracks[0].staves[0].bars
  assert.equal(bars[1].voices[0].beats[0].isFullBarRest, true)
  assert.equal(bars[2].voices[0].beats[1].isRest, true)
  assert.ok(warnings.some(w => w.includes('3마디')))
  assert.deepEqual(notesOf(midi), [[0, 0, 59, 3840], [0, 7680, 55, 960], [0, 11520, 45, 3840]])
})

test('rejects ambiguous attacks, broken links and notes that would change pitch when read back', () => {
  const cases = [
    [solo([beat(0, 1, [note(0, 0, { tie: true })])]), /붙임줄/],
    [solo([beat(0, 2, [note()]), beat(9, 2, [note(0, 2, { tie: true })])]), /프렛|붙임줄/],
    [solo([beat(0, 1, [note(0, 3, { hammer: true })])]), /해머온/],
    [solo([beat(0, 1, [note(0, 3, { slide: { into: 3, out: 0, steps: 0 } })])]), /슬라이드/],
    [solo([beat(0, 1, [note(), note(0, 5)])]), /같은 줄/],
    [solo([beat(0, 1, [note(6, 0)])]), /줄 번호/],
    [solo([beat(0, 1, [note(0, 30)])]), /프렛/],
    [solo([beat(0, 1, [note()]), beat(9, 4)]), /마디 길이/],
    [solo([beat(1, 1, [note()])], [beat(2, 4, [note(2)])]), /성부 시작/],
    [solo([beat(1, 2), beat(5, 2)], [beat(1, 4), beat(5, 2)]), /서로 다른 시각/],
    [solo([beat(1, 8, [note()], { tuplet: { actual: 3, normal: 2, group: 'start' } })]), /잇단음/],
    [solo([beat(1, 8, [note()], { tuplet: { actual: 7, normal: 4, group: 'start' } })]), /GP 틱/],
  ]
  for (const [doc, reason] of cases) {
    const before = structuredClone(doc)
    assert.throws(() => convert(doc), reason)
    assert.deepEqual(doc, before)
  }
})

test('refuses conflicting scores or tempos and malformed assignments before returning a copy', () => {
  const regular = () => solo([beat(0, 1, [note()])])
  for (const damage of [
    guitar => { guitar.guitars[0].tuning[0] = 127; guitar.guitars[0].capo = 3 },
    guitar => { guitar.guitars.push(instrument(1)) },
    guitar => { guitar.guitarIns.push({ system: 0, staff: 0, position: 0, mask: 4 }) },
    guitar => { guitar.guitarIns.push(...[1, 1].map(mask => ({ system: 0, staff: 0, position: 0, mask }))) },
    guitar => { guitar.systems[0].staves[0].strings = 4 },
    guitar => { guitar.systems[0].bars[0].repeatStart = true },
    guitar => { guitar.tempos.push({ system: 0, position: 4, bpm: 120 }) },
    guitar => { guitar.tempos.push({ system: 0, position: 0, bpm: 37.5 }) },
  ]) {
    const doc = regular()
    damage(doc.scores[0])
    assert.throws(() => convert(doc))
  }
  for (const changes of [{ keySignature: 2 }, { minor: true }, { numerator: 3 }, { repeatCount: 2 }]) {
    const doc = regular()
    doc.scores[1] = source('bass', [{ bars: [bar(0, changes)], staves: [staff([beat(2, 1)])] }], [instrument()])
    assert.throws(() => convert(doc), /1마디/)
  }
  const doc = regular()
  doc.scores[0].tempos.push({ system: 0, position: 0, bpm: 70 })
  doc.scores[1] = { ...regular().scores[0], kind: 'bass', tempos: [{ system: 0, position: 0, bpm: 90 }] }
  assert.throws(() => convert(doc), /빠르기/)
  doc.scores[1].systems.push(...structuredClone(doc.scores[1].systems))
  assert.throws(() => convert(doc), /마디 수/)
})

test('rejects scores that exceed the GP reader budget before expanding empty measures', () => {
  class SmallSettings extends engine.Settings {
    constructor() {
      super()
      this.importer.maxDecodingBufferSize = 128
    }
  }
  const doc = solo([]), before = structuredClone(doc)
  assert.throws(() => powerTabScore({ ...engine, Settings: SmallSettings }, doc), /읽기 한도/)
  assert.deepEqual(doc, before)
})

test('keeps the original bytes if GP cannot preserve the decoded notes or markers', () => {
  const bytes = powerTabFixture(), original = bytes.slice()
  const { ScoreLoader } = engine.importer
  for (const damage of [
    score => { score.masterBars[0].tempoAutomations[0].value = 72 },
    score => { score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].fret = 3 },
  ]) {
    function loadScoreFromBytes(...args) {
      const copy = ScoreLoader.loadScoreFromBytes(...args)
      damage(copy)
      return copy
    }
    const reader = { ...engine, importer: { ScoreLoader: { loadScoreFromBytes } } }
    assert.throws(() => powerTabScore(reader, readPowerTab(bytes)), /1마디/)
    assert.deepEqual(bytes, original)
  }
})
