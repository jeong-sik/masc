import test from 'node:test'
import assert from 'node:assert/strict'
import { scaleOf } from '../studio-web/harmony.mjs'
import { exerciseMidi } from '../studio-web/note-midi.mjs'
import { keyPlaces, neckPlaces, oneOctave, practiceOrder } from '../studio-web/scale-path.mjs'
import { importMidiSource, midiSourcePattern } from '../midi-source.mjs'

const guitar = { tuning: [64, 59, 55, 50, 45, 40], frets: 24, capo: 0, clef: 'treble8' }
const placed = steps => steps.map(step => step.string + ':' + step.fret)

test('the pentatonic box and the major scale lie under one hand, with a stretch only where a note needs it', () => {
  const box = neckPlaces(scaleOf({ tonic: 'A', scale: 'minor pentatonic' }), guitar).find(place => place.home)
  assert.deepEqual([box.from, box.to], [5, 8])
  assert.deepEqual(placed(box.steps), ['6:5', '6:8', '5:5', '5:7', '4:5', '4:7', '3:5', '3:7', '2:5', '2:8', '1:5', '1:8'])
  const major = scaleOf({ tonic: 'A', scale: 'major' }), home = neckPlaces(major, guitar).find(place => place.home)
  assert.deepEqual(placed(oneOctave(home.steps, major)), ['6:5', '6:7', '5:4', '5:5', '5:7', '4:4', '4:6', '4:7'])
})

test('every place plays each note of the scale once on its way up, in any tuning that it is offered for', () => {
  const tunings = [guitar, { ...guitar, tuning: [64, 59, 55, 50, 45, 38] }, { tuning: [43, 38, 33, 28], frets: 20, capo: 2 },
    { tuning: [69, 64, 60, 67], frets: 15, capo: 0 }]
  for (const instrument of tunings) for (const name of ['major', 'harmonic minor', 'minor pentatonic', 'whole tone']) {
    const scale = scaleOf({ tonic: 'E', scale: name }), classes = new Set(scale.notes.map(note => note.pc))
    const places = neckPlaces(scale, instrument)
    assert(places.some(place => place.home), name)
    for (const { steps } of places) {
      const [low, high] = [steps[0].pitch, steps.at(-1).pitch]
      assert.deepEqual(steps.map(step => step.pitch), Array.from({ length: high - low + 1 }, (_, i) => low + i).filter(pitch => classes.has(pitch % 12)))
      for (const { pitch, string, fret } of steps) assert.equal(instrument.tuning[string - 1] + instrument.capo + fret, pitch)
    }
  }
})

test('a keyboard gets two octaves from the tonic', () => {
  const scale = scaleOf({ tonic: 'D', scale: 'dorian' })
  const [{ steps }] = keyPlaces(scale, { tuning: [21], frets: 87, capo: 0, chromatic: true })
  assert.deepEqual([steps[0].pitch, steps.at(-1).pitch, steps.length], [62, 86, 15])
  assert.equal(oneOctave(steps, scale).at(-1).pitch, 74)
})

test('an exercise goes up and comes back to where it began', () => {
  assert.deepEqual(practiceOrder(4, 'line'), [0, 1, 2, 3, 2, 1, 0])
  assert.deepEqual(practiceOrder(4, 'thirds'), [0, 2, 1, 3, 1, 2, 0])
  assert.deepEqual(practiceOrder(4, 'three'), [0, 1, 2, 1, 2, 3, 2, 1, 2, 1, 0])
  // Too few notes for the group: play them in line.
  assert.deepEqual(practiceOrder(2, 'four'), [0, 1, 0])
})

test('the notes of an exercise share each beat evenly, and the last one fills the bar', async () => {
  const { midi, stepTicks, endTick } = exerciseMidi({ bpm: 90, pitches: [57, 60, 62, 64, 67], notesPerBeat: 3, channel: 2 }, { program: 27, level: 100, pan: 64 })
  const heard = midiSourcePattern(importMidiSource(await midi))
  assert.deepEqual([stepTicks, endTick, heard.ticks], [160, 1920, 1920])
  assert.deepEqual(heard.notes.map(n => [n.start, n.duration, n.pitch]), [[0, 160, 57], [160, 160, 60], [320, 160, 62], [480, 160, 64], [640, 1280, 67]])
  assert(heard.notes[3].velocity > heard.notes[4].velocity)
})
