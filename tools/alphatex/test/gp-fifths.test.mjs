import assert from 'node:assert/strict'
import test from 'node:test'
import { exporter, model } from '@coderline/alphatab'
import { exportMidiSource, importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { playScore } from '../score-midi.mjs'
import { readScore } from '../score-reader.mjs'

const octave = 12, fifth = 7, mostAccidentals = 7
const { Major, Minor } = model.KeySignatureType
const pc = value => (value % octave + octave) % octave
const tonic = (fifths, mode) => pc((mode === Minor ? 9 : 0) + fifth * fifths)
const encode = score => new exporter.Gp7Exporter().export(score)
const keys = staff => staff.bars.map(b => [b.keySignature, b.keySignatureType])

test('each written GP tonic sounds in the concert key for every transposition, signature and mode', () => {
  const signatures = []
  for (let n = -mostAccidentals; n <= mostAccidentals; n++) signatures.push([n, Major], [n, Minor])
  // Keep the first part at concert pitch so that writing the master keys
  // does not rely on the transposed reader being correct.
  const shifts = Array.from({ length: octave }, (_, index) => index === 0 ? 0 : index - octave)
  const bars = signatures.map(() => ':1 r').join(' | ')
  const { score } = readScore(shifts.map((_, i) => '\\track "Part ' + i + '" \\instrument 25 ' + bars).join(' '))
  for (const [i, track] of score.tracks.entries()) track.staves[0].displayTranspositionPitch = shifts[i]
  const concert = score.tracks[0].staves[0]
  for (const [i, [count, mode]] of signatures.entries()) {
    concert.bars[i].keySignature = count
    concert.bars[i].keySignatureType = mode
  }

  const { score: copy } = readScore(encode(score))
  assert.deepEqual(keys(copy.tracks[0].staves[0]), signatures)
  assert.equal(copy.tracks.length, shifts.length)
  for (const [i, shift] of shifts.entries()) {
    const part = copy.tracks[i].staves[0]
    assert.equal(part.displayTranspositionPitch, shift)
    assert.equal(part.bars.length, signatures.length)
    for (const [bar, [count, mode]] of signatures.entries()) {
      const { keySignature: written, keySignatureType: type } = part.bars[bar]
      const where = 'offset ' + shift + ', concert fifths ' + count + ', mode ' + mode
      assert.ok(Number.isInteger(written) && Math.abs(written) <= mostAccidentals, where)
      assert.equal(type, mode, where)
      assert.equal(pc(tonic(written, type) + shift), tonic(count, mode), where)
      if (shift === -1 && count === 0) assert.equal(written, -5, where)
    }
  }
})

test('a B instrument in the first GP part exports concert G, C and A minor to the other part and MIDI', () => {
  // Supply written keys directly. A matching error on read and write
  // must not be able to make a round trip pass.
  const { score } = readScore('\\track "B" \\instrument 25 :1 r | :1 1.2 | :1 r ' +
    '\\track "Concert" \\instrument 25 :1 0.1 | :1 r | :1 r')
  const [part, concert] = score.tracks.map(t => t.staves[0])
  part.displayTranspositionPitch = -1
  concert.displayTranspositionPitch = 0
  const writtenKeys = [[-4, Major], [-5, Major], [-5, Minor]]
  for (const [i, [count, mode]] of writtenKeys.entries()) {
    part.bars[i].keySignature = count
    part.bars[i].keySignatureType = mode
  }
  const source = encode(score)
  const { score: copy } = readScore(source)
  const concertKeys = [[1, Major], [0, Major], [0, Minor]]
  assert.deepEqual(keys(copy.tracks[0].staves[0]), writtenKeys)
  assert.deepEqual(keys(copy.tracks[1].staves[0]), concertKeys)
  const note = copy.tracks[0].staves[0].bars[1].voices[0].beats[0].notes[0]
  assert.deepEqual([note.realValue, note.displayValueWithoutBend, note.string, note.fret], [60, 61, 5, 1])

  const { midi, bars } = playScore(source)
  const { events, notes } = midiSourcePattern(importMidiSource(exportMidiSource(midi)))
  const changes = events.filter(e => e.kind === 'meta' && e.type === 0x59)
  assert.deepEqual(changes.map(e => [e.tick, ...e.data]), bars.map(({ tick, index }) => [tick, ...concertKeys[index]]))
  assert.deepEqual(notes.map(n => [n.start, n.pitch]).sort(([a], [b]) => a - b), [[bars[0].tick, 64], [bars[1].tick, 60]])
})
