// A song that two editors change at once. Each state of it holds the tracks of its
// file and the added parts. Tracks, parts and notes keep their IDs through a save,
// so what one editor changed can be put on what the other one saved. The tracks of
// the file are the same ones, in one order, in every state.
import { lacksChannel, neutralSound, validatePartRoutes } from '../studio-performance.mjs'
import { editOverlaps } from './note-edits.mjs'

const noteFields = ['tick', 'duration', 'pitch', 'velocity']
const soundFields = ['program', 'level', 'pan']

const byId = items => new Map(items.map(item => [item.id, item]))
// A volume or pan that is not set is the neutral one, which a phrase file writes down.
const sameFields = (a, b, names) => names.every(name => (a[name] ?? neutralSound[name]) === (b[name] ?? neutralSound[name]))
// Whether two states of a track or part hold the same. A save makes new objects of
// everything, and can put notes in another order.
function isSame(a, b) {
  if (a === b) return true
  if (!sameFields(a, b, ['id', 'name', 'channel', ...soundFields]) || !sameFields(a.sound ?? {}, b.sound ?? {}, soundFields)
    || a.notes.length !== b.notes.length) return false
  const notes = byId(b.notes)
  return a.notes.every(note => notes.has(note.id) && sameFields(note, notes.get(note.id), noteFields))
}
const without = (item, names) => Object.fromEntries(Object.entries(item).filter(([name]) => !names.includes(name)))

// The fields of `saved`, with those that differ between `was` and `now` as they are now.
function mergedFields(was, now, saved, names) {
  const changed = names.filter(name => !sameFields(now, was, [name]) && !sameFields(now, saved, [name]))
  if (!changed.length) return saved
  return { ...without(saved, changed), ...Object.fromEntries(changed.filter(name => now[name] !== undefined).map(name => [name, now[name]])) }
}

// A note that either editor took away is gone, and one that either put in is there.
// Undefined where one that was changed here is gone there. A Keeper that gives a note
// another pitch or place puts a new one in, and the change would be lost unseen.
function mergedNotes(was, now, saved) {
  if (now === was) return saved
  const before = byId(was), here = byId(now), there = byId(saved)
  if (now.some(note => before.has(note.id) && !there.has(note.id) && !sameFields(note, before.get(note.id), noteFields))) return undefined
  return [...saved.flatMap(note => {
    // One put in here is there too after a save whose answer was lost.
    if (!before.has(note.id)) return [here.get(note.id) ?? note]
    return here.has(note.id) ? [mergedFields(before.get(note.id), here.get(note.id), note, noteFields)] : []
  }), ...now.filter(note => !before.has(note.id) && !there.has(note.id))]
}

function mergedPart(was, now, saved) {
  const notes = mergedNotes(was.notes, now.notes, saved.notes)
  return notes && { ...mergedFields(was, now, saved, ['name', ...soundFields]), notes }
}
function mergedTrack(was, now, saved) {
  const notes = mergedNotes(was.notes, now.notes, saved.notes)
  const sound = mergedFields(was.sound ?? {}, now.sound ?? {}, saved.sound ?? {}, soundFields)
  return notes && { ...without(saved, ['sound']), ...(Object.keys(sound).length ? { sound } : {}), notes }
}

// Undefined where one editor took a track, part or note away and the other went on with it.
function mergedItems(base, mine, theirs, merged) {
  const before = byId(base), here = byId(mine), there = byId(theirs), result = []
  for (const saved of theirs) {
    const was = before.get(saved.id), now = here.get(saved.id)
    // One that was added here is there too after a save whose answer was lost.
    if (!was) result.push(now ? merged({ ...saved, notes: [] }, now, saved) : saved)
    else if (now) result.push(now === was ? saved : merged(was, now, saved))
    else if (!isSame(was, saved)) return undefined
  }
  for (const now of mine) {
    if (there.has(now.id)) continue
    if (!before.has(now.id)) result.push(now)
    else if (!isSame(before.get(now.id), now)) return undefined
  }
  return result.includes(undefined) ? undefined : result
}

// Whether notes that were changed here fall on others of their key.
function clashes(tracks, parts, saved) {
  return tracks.some((track, index) => {
    const before = saved[index]
    if (before.notes === track.notes) return false
    const was = byId(before.notes), here = byId(track.notes)
    const changes = [...track.notes.filter(note => note !== was.get(note.id)).map(note => [was.get(note.id), note]),
      ...before.notes.filter(note => !here.has(note.id)).map(note => [note, undefined])]
    return editOverlaps({ tracks: tracks.with(index, before), parts }, before, changes)
  })
}

// What another editor saved, with what was changed here since `base` on top, or
// `theirs` itself where it has all of that. Undefined where the two do not go together,
// as with different edits of one recording or two new parts on one channel of a phrase file.
export function mergedSong(song, base, mine, theirs) {
  if (song.kind === 'audio') return sameFields(mine.audioEdit, theirs.audioEdit, Object.keys(theirs.audioEdit)) ? theirs : undefined
  const tracks = mergedItems(base.tracks, mine.tracks, theirs.tracks, mergedTrack)
  const parts = mergedItems(base.parts, mine.parts, theirs.parts, mergedPart)
  if (!tracks || !parts || clashes(tracks, parts, theirs.tracks)) return undefined
  // Each editor took away the part that the other left. A phrase file needs one.
  if (song.kind === 'phrase' && !parts.length) return undefined
  if (parts.some((part, index) => lacksChannel(song, parts.slice(0, index), part))) return undefined
  try { validatePartRoutes(parts, tracks) } catch { return undefined }
  const areSame = (items, saved) => items.length === saved.length && items.every((item, index) => isSame(item, saved[index]))
  return areSame(tracks, theirs.tracks) && areSame(parts, theirs.parts) ? theirs : { tracks, parts, ...(mine.lacking && { lacking: mine.lacking }) }
}

// Makes an earlier or undone state of the song one to go to after a save turned `base`
// into `saved`. A note that the file no longer holds is one to put in, with a new ID.
// `gone`: the saves from elsewhere that the file lost with this one. No state lacks them any more.
export function restoring(song, base, saved, gone = []) {
  const stillLacking = ({ lacking = [] }) => {
    const left = lacking.filter(revision => !gone.includes(revision))
    return left.length ? { lacking: left } : {}
  }
  if (song.kind === 'audio') return state => ({ audioEdit: state.audioEdit, ...stillLacking(state) })
  const renamed = new Map()
  for (const [index, { notes }] of base.tracks.entries()) {
    const kept = byId(saved.tracks[index].notes)
    for (const note of notes) if (!kept.has(note.id)) renamed.set(note.id, 'new:' + crypto.randomUUID())
  }
  // Most states share most of their tracks.
  const done = new WeakMap()
  const restored = track => {
    if (!done.has(track)) done.set(track, !track.notes.some(note => renamed.has(note.id)) ? track
      : { ...track, notes: track.notes.map(note => renamed.has(note.id) ? { ...note, id: renamed.get(note.id) } : note) })
    return done.get(track)
  }
  return state => ({ tracks: state.tracks.map(restored), parts: state.parts, ...stillLacking(state) })
}

// Puts a state that was undone on top of a save from elsewhere. Where the two do not go
// together it stays in place of the save, and `lacking` names the saves that it lacks.
// A step outlives the save, so it must not hold the song with its whole file.
export const redoing = ({ id, kind, revision }, base, saved, restore) => state =>
  mergedSong({ id, kind }, base, state, saved) ?? { ...restore(state), lacking: [...state.lacking ?? [], revision] }

// Undo and redo go by steps, functions that give the state they lead to. A save changes
// where every step leads, and each is worked out only when it is taken, so that a long
// history does not hold the page up. The dashboard keeps the steps when it closes the page.
// They are made here, where they cannot keep the page itself in memory.
export const stepTo = state => () => state
export const changedSteps = (steps, change) => steps.map(step => () => change(step()))

// The tracks and parts that two states of a song do not have alike.
export function changedTracks(base, theirs) {
  const before = byId([...base.tracks, ...base.parts]), after = [...theirs.tracks, ...theirs.parts], there = byId(after)
  return [...after.filter(track => !before.has(track.id) || !isSame(track, before.get(track.id))), ...[...before.values()].filter(({ id }) => !there.has(id))]
}
