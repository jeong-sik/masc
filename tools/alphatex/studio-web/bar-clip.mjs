// Whole bars of one or more tracks, to put over other bars of the same or of
// another track. Silence counts: a copied bar takes the place of what was there.
import { phraseOf, placed } from './note-edits.mjs'

const endOf = note => note.tick + note.duration

export function barClip(ppq, { startTick, endTick }, tracks, stringsOf, joinsOf) {
  const length = endTick - startTick
  const lanes = tracks.map(track => {
    // What sounds in the bars, cut at their first and last bar line.
    const notes = track.notes.filter(note => note.duration && note.tick < endTick && endOf(note) > startTick).map(note => {
      const tick = Math.max(note.tick, startTick)
      return { ...note, tick, duration: Math.min(endOf(note), endTick) - tick }
    })
    return { id: track.id, name: track.name, notes: notes.length
      ? phraseOf(notes, ppq, () => ({ start: startTick, ticks: length }), stringsOf(track), joinsOf(track)).notes : [] }
  })
  return { ppq, length, lanes }
}

// Where each lane goes. Bars of one track go to the track that is chosen now. Bars of
// every track go back to their own, also when only one of them could be copied.
export const landing = (clip, tracks, chosen) => clip.lanes.map(lane =>
  ({ lane, t: clip.every ? tracks.find(track => track.id === lane.id) : chosen }))
export const clipLength = (clip, ppq) => Math.round(clip.length * ppq / clip.ppq)
export const laneNotes = (clip, lane, at, ppq) => placed({ ppq: clip.ppq, notes: lane.notes }, at, ppq)

// What makes room on a track: nothing sounds between the two ticks. A note held into
// them ends there, and one held out of them is struck again where they end. A note that
// does both becomes two. The second one comes as fields without an id, next to its source.
export function clearing(track, startTick, endTick) {
  return track.notes.flatMap(note => {
    const end = endOf(note), before = note.tick < startTick, after = end > endTick
    if (note.tick >= endTick || before && end <= startTick) return []
    const rest = { tick: endTick, duration: end - endTick }
    if (!before) return [[note, after ? { ...note, ...rest } : undefined]]
    const head = [note, { ...note, duration: startTick - note.tick }]
    if (!after) return [head]
    const { pitch, velocity, release } = note
    return [head, [undefined, { ...rest, pitch, velocity, ...(release && { release }) }, note]]
  })
}
