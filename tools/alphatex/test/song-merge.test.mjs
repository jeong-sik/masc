import test from 'node:test'
import assert from 'node:assert/strict'
import { mergedSong } from '../studio-web/song-merge.mjs'

const note = (id, tick, pitch) => ({ id, tick, duration: 240, pitch, velocity: 90 })
const bass = { id: 'track-0-0', name: 'Bass', channel: 0, notes: [note('a', 0, 40)] }
const lead = { id: 'lead', name: 'Lead', channel: 1, program: 80, notes: [note('h', 0, 84)] }
const played = (item, ...notes) => ({ ...item, notes: [...item.notes, ...notes] })
const state = (track, ...parts) => ({ tracks: [track], parts })
const merged = (base, mine, theirs) => mergedSong({ id: 'song', kind: 'midi' }, base, mine, theirs)

test('what two editors changed at once is all in the merged song', () => {
  const theirs = played(bass, note('k', 480, 41))
  assert.deepEqual(merged(state(bass), state({ ...bass, sound: { level: 70 } }), state(theirs)), state({ ...theirs, sound: { level: 70 } }))
  assert.deepEqual(merged(state(bass, lead), state(bass, { ...lead, level: 70 }), state(theirs, lead)), state(theirs, { ...lead, level: 70 }))
  // A part taken away here stays away.
  assert.deepEqual(merged(state(bass, lead), state(bass), state(theirs, lead)), state(theirs))
  // A new part of both, as after a save whose answer was lost, holds the notes of both.
  const both = merged(state(bass), state(bass, played(lead, note('m', 480, 85))), state(bass, played(lead, note('k', 960, 86))))
  assert.deepEqual(both.parts[0].notes.map(({ id }) => id).sort(), ['h', 'k', 'm'])
})

test('a part that one editor took away while the other changed it is left to the musician', () => {
  const changed = state(bass, played(lead, note('m', 480, 85)))
  assert.equal(merged(state(bass, lead), changed, state(bass)), undefined)
  assert.equal(merged(state(bass, lead), state(bass), changed), undefined)
})

test('a note that was changed here and taken away there is left to the musician', () => {
  const a = bass.notes[0], h = lead.notes[0], only = (item, ...notes) => ({ ...item, notes })
  // A Keeper gives a note another pitch by putting a new one in its place.
  const theirs = state(only(bass, note('k', 0, 45)), only(lead, note('l', 0, 86)))
  for (const mine of [state(only(bass, { ...a, velocity: 120 }), lead), state(only(bass, { ...a, tick: 480 }), lead),
    state(bass, only(lead, { ...h, duration: 480 }))]) assert.equal(merged(state(bass, lead), mine, theirs), undefined)
  // What was left alone here does not hold it up.
  assert.deepEqual(merged(state(bass, lead), state(played(bass, note('m', 480, 41)), lead), theirs),
    state(only(bass, note('k', 0, 45), note('m', 480, 41)), theirs.parts[0]))
})

test('a phrase file is not left without a part', () => {
  const file = (...parts) => ({ tracks: [], parts }), pads = { ...lead, id: 'pads' }
  assert.equal(mergedSong({ id: 'riff', kind: 'phrase' }, file(lead, pads), file(lead), file(pads)), undefined)
})

test('two edits of one recording go together only where they are the same', () => {
  const edit = (gainDb, fadeInFrames = 0) => ({ audioEdit: { startFrame: 0, endFrame: 8000, gainDb, fadeInFrames, fadeOutFrames: 0 } })
  const saved = edit(-6), take = mine => mergedSong({ id: 'take', kind: 'audio' }, edit(0), mine, saved)
  // As after a save whose answer was lost.
  assert.equal(take(edit(-6)), saved)
  assert.equal(take(edit(-3)), undefined)
  assert.equal(take(edit(-6, 400)), undefined)
})
