import assert from 'node:assert/strict'
import test from 'node:test'
import * as engine from '@coderline/alphatab'
import * as xml from '@xmldom/xmldom'
import * as zip from 'fflate'
import { midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { playScore } from '../score-midi.mjs'
import { guitarProBytes } from '../studio-gp.mjs'
import { writeGpScore } from '../studio-gp-writer.mjs'

const writer = { engine, zip, xml }
const note = (pitch, tick, duration) => ({ pitch, tick, duration, velocity: 90 })
const options = { staff: 'auto', dotted: true, triplets: true, voices: false }
const track = (notes, transcription, id = 'keys') =>
  ({ id, name: id, channel: 0, program: 0, notes, transcription })
const song = (...tracks) => ({
  title: 'Meter', kind: 'midi', ppq: 960, ticks: 3840,
  tempos: [{ tick: 0, bpm: 120 }], meters: [{ tick: 0, numerator: 4, denominator: 4 }],
  tracks, parts: [],
})
const first = (score, index = 0) => score.tracks[index].staves[0].bars[0]
const attacks = midi => midiSourcePattern(midi).notes.map(n => [n.track, n.start, n.pitch, n.duration])
  .sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2] || a[3] - b[3])

test('the Node adapter retains one melodic voice and separate drum releases without import settings', () => {
  const input = song(track([note(60, 0, 960), note(67, 480, 240)]))
  input.parts.push({ ...track([note(36, 0, 480), note(42, 0, 240)], undefined, 'kit'), channel: 9 })
  const direct = playScore(guitarProBytes(input))
  const shared = writeGpScore(writer, input)
  for (const score of [direct.score, shared.score]) {
    const [voice] = first(score).voices
    assert.equal(first(score).voices.length, 1)
    assert.equal(voice.beats[1].notes.length, 2)
    assert.ok(voice.beats[1].notes[0].isTieDestination)
    assert.equal(first(score, 1).voices.length, 2)
  }
  assert.deepEqual(attacks(direct.midi), [[0, 0, 60, 960], [0, 480, 67, 240], [1, 0, 36, 480], [1, 0, 42, 240]])
  assert.deepEqual(attacks(playScore(shared.bytes).midi), attacks(direct.midi))
  input.parts[0].transcription = options
  const combined = playScore(writeGpScore(writer, input).bytes)
  assert.equal(first(combined.score, 1).voices.length, 1)
  assert.deepEqual(attacks(combined.midi), attacks(direct.midi))
})

test('dot and triplet choices apply independently to notes and rests, including parts', () => {
  const held = [note(60, 0, 720)]
  const input = song(track(held, options))
  input.parts.push(track(held, { ...options, dotted: false, triplets: false }, 'part'))
  const { score, bytes } = writeGpScore(writer, input)
  assert.equal(first(score).voices[0].beats[0].dots, 1)
  const plain = first(score, 1).voices[0].beats
  assert.ok(plain.every(b => !b.dots && !b.hasTuplet))
  assert.deepEqual(plain.filter(b => !b.isRest).map(b => b.playbackDuration), [480, 240])
  assert.ok(plain[1].notes[0].isTieDestination)
  assert.deepEqual(attacks(playScore(bytes).midi), [[0, 0, 60, 720], [1, 0, 60, 720]])
  const mixed = writeGpScore(writer, song(track(held, { ...options, dotted: false })))
  assert.deepEqual(first(mixed.score).voices[0].beats.filter(b => !b.isRest).map(b => b.playbackDuration), [480, 240])

  const triplet = [note(60, 320, 320)]
  const allowed = writeGpScore(writer, song(track(triplet, { ...options, dotted: false })))
  const beats = first(allowed.score).voices[0].beats
  assert.ok(beats[0].isRest && beats[0].hasTuplet)
  assert.equal(beats[1].tupletNumerator, 3)
  assert.ok(beats.every(b => !b.dots))
  assert.deepEqual(attacks(playScore(allowed.bytes).midi), [[0, 320, 60, 320]])
  for (const tick of [0, 320]) {
    const noTriplet = track([note(60, tick, 320)], { ...options, triplets: false })
    assert.throws(() => guitarProBytes(song(noTriplet)), { cause: { kind: 'duration', ticks: 320, ppq: 960 } })
  }
})

test('a fractional tempo and a change within a bar round-trip through the GP and the generated MIDI', () => {
  const input = song(track([note(60, 960, 960)], options))
  const later = 60e6 / 460001
  input.tempos = [{ tick: 0, bpm: 93.75 }, { tick: 960, bpm: later }]
  const { bytes, score } = writeGpScore(writer, input)
  assert.deepEqual(score.masterBars[0].tempoAutomations.map(t => [t.ratioPosition, t.value]), [[0, 93.75], [0.25, later]])
  const played = midiSourcePattern(playScore(bytes).midi)
  assert.deepEqual(played.events.map(tempoEvent).filter(Boolean).map(t => [t.tick, t.micros]), [[0, 640000], [960, 460001]])
  assert.equal(played.notes[0].seconds, 0.64)
})

test('the returned model is the one read from the output, and altered notation or playback is rejected', () => {
  const input = song(track([note(60, 0, 960)], options))
  let reopened
  const result = writeGpScore(writer, input, { read(bytes) {
    reopened = playScore(bytes)
    return reopened
  } })
  assert.equal(result.score, reopened.score)
  assert.throws(() => writeGpScore(writer, input, { read(bytes) {
    const decoded = playScore(bytes)
    first(decoded.score).voices[0].beats[0].dots = 1
    return decoded
  } }))
  const other = playScore(guitarProBytes(song(track([note(61, 0, 960)]))))
  assert.throws(() => writeGpScore(writer, input, { read: () => other }))
})

test('an untied keyboard part at whole BPM reopens without an XML runtime', () => {
  const keys = track([note(60, 0, 960), note(67, 960, 960)], { ...options, staff: 'treble' })
  const { bytes } = writeGpScore({ engine, zip, xml: {} }, song(keys))
  const raw = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  assert.equal(raw.tracks[0].staves[0].isStringed, true)
  const { score, midi } = playScore(bytes)
  assert.equal(score.tracks[0].staves[0].isStringed, false)
  assert.deepEqual(attacks(midi), [[0, 0, 60, 960], [0, 960, 67, 960]])
})

test('reopening checks the selected notation even when the exported notes sound identical', () => {
  const keys = track([note(60, 0, 960)], { ...options, staff: 'treble' })
  const kit = { ...track([note(36, 0, 480)], options, 'kit'), channel: 9 }
  const input = song(keys, kit)
  const { bytes } = writeGpScore(writer, input)
  const { score, midi } = playScore(bytes)
  for (const part of score.tracks) {
    assert.equal(part.staves[0].showStandardNotation, true)
    assert.equal(part.staves[0].showTablature, false)
  }
  assert.deepEqual(attacks(midi), [[0, 0, 60, 960], [1, 0, 36, 480]])
  for (const flag of ['showStandardNotation', 'showTablature', 'showSlash', 'showNumbered']) {
    const reopened = playScore(bytes)
    const staff = reopened.score.tracks[0].staves[0]
    staff[flag] = !staff[flag]
    assert.throws(() => writeGpScore(writer, input, { read: () => reopened }), flag)
  }
})

test('an explicit TAB part still requires the original tuning and fingering', () => {
  const input = song(track([note(64, 0, 960)], { ...options, staff: 'tab' }))
  const { bytes, score } = writeGpScore(writer, input)
  assert.equal(score.tracks[0].staves[0].showTablature, true)
  for (const change of [
    staff => { staff.capo++ },
    staff => { staff.tuning[0]++ },
    staff => { staff.bars[0].voices[0].beats[0].notes[0].fret++ },
  ]) {
    const reopened = playScore(bytes)
    change(reopened.score.tracks[0].staves[0])
    assert.throws(() => writeGpScore(writer, input, { read: () => reopened }))
  }
})

test('rejects oversized scores and invalid clocks, keys or options without changing the input', () => {
  const input = song(track([note(60, 0, 960)], options))
  const before = structuredClone(input)
  assert.throws(() => writeGpScore(writer, input, { maxLength: 1 }))
  assert.throws(() => writeGpScore(writer, input, { maxLength: 1024 }))
  assert.throws(() => writeGpScore(writer, { ...input, ticks: Number.MAX_SAFE_INTEGER }))
  assert.throws(() => writeGpScore(writer, { ...input, ppq: Infinity }))
  assert.throws(() => writeGpScore(writer, { ...input, meters: [{ tick: 0, numerator: 256, denominator: 4 }] }))
  assert.throws(() => writeGpScore(writer, song(track([note(undefined, 0, 960)]))))
  for (const invalid of [{ dotted: 0 }, { triplets: null }, { voices: 'false' }, { staff: 'unknown' }])
    assert.throws(() => writeGpScore(writer, song(track([], { ...options, ...invalid }))))
  assert.deepEqual(input, before)
})
