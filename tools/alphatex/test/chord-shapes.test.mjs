import { test } from 'node:test'
import assert from 'node:assert/strict'
import { checkedInstrument, tunings } from '../studio-sheet.mjs'
import { chordRequest, chordShapes, inspectShape } from '../studio-web/chord-shapes.mjs'
import { readChord } from '../studio-web/harmony.mjs'

const neck = (tuning, capo = 0, frets = 24) => checkedInstrument({ tuning, capo, frets, clef: 'treble8' })
const guitar = neck(tunings.Guitar)
const lowest = shape => Math.min(...shape.notes.map(n => n.pitch))
const pitchClasses = notes => new Set(notes.map(n => n.pitch % 12))

test('reads a compound extension before a bass and keeps alterations distinct from omitted frets', () => {
  assert.deepEqual(readChord('F♯m6/9/C♯').notes.map(n => n.pc), [1, 6, 9, 3, 8])
  assert.deepEqual(readChord('C7(b9,#11)').notes.map(n => n.name), ['C', 'E', 'G', 'Bb', 'Db', 'F#'])
  const request = chordRequest('C7(b9,#11)/E', new Set([7, 4]))
  assert.deepEqual(request.tones.map(n => n.pc), [0, 4, 10, 1, 6])
  assert.deepEqual(request.missing.map(n => n.pc), [7])
  assert.equal(request.bass.pc, 4)
  for (const bad of ['C6/9/', 'C6/9/C/E', 'C(4)', 'C7(#9,b9)', 'C7(#5,b13)', 'label', 'C7()'])
    assert.throws(() => readChord(bad))
})

test('each voicing covers the requested tones and puts the requested bass below all other strings', () => {
  for (const symbol of ['C', 'F#7', 'Cmaj7/E', 'C/D', 'Bb9', 'Am7/G', 'C6/9/E', 'C7(b9)/E']) {
    const request = chordRequest(symbol)
    const shapes = chordShapes(guitar, request)
    assert.ok(shapes.length > 0, symbol)
    for (const shape of shapes) {
      const { notes, low, high, groups } = shape
      assert.equal(lowest(shape) % 12, request.bass.pc, symbol)
      assert.deepEqual(pitchClasses(notes), new Set(request.tones.map(n => n.pc)), symbol)
      assert.equal(new Set(notes.map(n => n.string)).size, notes.length)
      assert.equal(new Set(notes.map(n => n.pitch)).size, notes.length)
      assert.ok(high - low < 4 && groups.length <= 4)
      for (const n of notes) assert.equal(guitar.tuning[n.string - 1] + n.fret, n.pitch)
      assert.equal(shape.symbol, symbol)
    }
  }
  assert.equal(chordShapes(guitar, chordRequest('C/D'))[0].inversion, -1)
})

test('open strings and octave doubles can be excluded independently', () => {
  const chord = chordRequest('F')
  const closed = chordShapes(guitar, chord, { open: false, double: false })
  assert.ok(closed.length)
  for (const { notes } of closed) {
    assert.equal(notes.length, 3)
    assert.ok(notes.every(note => note.fret > 0))
  }
  assert.ok(chordShapes(guitar, chord, { open: false }).some(shape => shape.notes.length > 3))
  assert.ok(chordShapes(guitar, chordRequest('C'), { double: false })
    .some(shape => shape.notes.length === 3 && shape.notes.some(note => !note.fret)))
})

test('a capo transposes every open string and reduces the remaining fret range', () => {
  const limited = neck(tunings.Guitar, 2, 5)
  const shapes = chordShapes(limited, chordRequest('D'))
  assert.ok(shapes.length)
  for (const { notes } of shapes) {
    for (const { pitch, string, fret } of notes) {
      assert.equal(pitch, limited.tuning[string - 1] + 2 + fret)
      assert.ok(fret >= 0 && fret <= 3)
    }
  }
  const open = shapes.find(shape => lowest(shape) === 50)
  assert.deepEqual(open.notes.map(n => [n.string, n.fret, n.pitch]), [
    [1, 0, 66], [2, 1, 62], [3, 0, 57], [4, 2, 54], [5, 3, 50],
  ])
  assert.deepEqual(chordShapes(neck(tunings.Guitar, 2, 2), chordRequest('D')), [])
})

test('a reentrant tuning uses the sounding bass even when it is not the last string', () => {
  const uke = neck(tunings.Ukulele)
  const open = chordShapes(uke, chordRequest('C6')).find(({ high }) => high === 0)
  assert.equal(open.notes.length, 4)
  assert.equal(open.notes.find(n => n.pitch === lowest(open)).string, 3)
  assert.equal(open.inversion, 0)
  const inversions = chordShapes(uke, chordRequest('C6/G'))
  assert.ok(inversions.length)
  assert.ok(inversions.every(shape => shape.high > 0 && lowest(shape) % 12 === 7))
})

test('omitting a fifth can free a short neck, but omitting the requested bass has no effect', () => {
  const instrument = neck([70, 63, 59], 1, 1)
  assert.deepEqual(chordShapes(instrument, chordRequest('Cmaj7')), [])
  const request = chordRequest('Cmaj7', new Set([0, 7]))
  const [shape] = chordShapes(instrument, request)
  assert.deepEqual(pitchClasses(shape.notes), new Set([0, 4, 11]))
  assert.deepEqual(shape.omitted.map(t => t.pc), [7])
  assert.deepEqual(chordShapes(instrument, chordRequest('Cmaj7/G', new Set([7]))), [])
})

test('a higher fret can sit on a barre while a ringing open string splits it', () => {
  const diagram = frets => frets.map((fret, i) => ({ string: i + 1, fret, pitch: guitar.tuning[i] + fret }))
  const shape = inspectShape(diagram([1, 1, 2, 3, 3, 1]))
  assert.equal(shape.symbol, 'F')
  assert.deepEqual(shape.groups.map(g => [g.fret, g.strings]), [[1, [1, 2, 6]], [2, [3]], [3, [4, 5]]])
  assert.deepEqual(inspectShape(diagram([1, 0, 1])).groups.map(g => g.strings), [[1], [3]])
  assert.equal(inspectShape(diagram([0, 5])).duplicate, true)
  assert.equal(inspectShape([]).bass, null)
})

test('a hand-edited inversion can be fed back into the chord picker even with a double sharp', () => {
  const notes = [57, 61, 65].map((pitch, i) => ({ pitch, string: i + 1, fret: 0 }))
  const shape = inspectShape(notes, chordRequest('C#aug'))
  assert.equal(shape.inversion, 2)
  assert.equal(shape.bass.name, 'G##')
  assert.equal(readChord(shape.symbol).notes[0].pc, 9)
  assert.deepEqual(pitchClasses(notes), new Set(readChord(shape.symbol).notes.map(n => n.pc)))
})
