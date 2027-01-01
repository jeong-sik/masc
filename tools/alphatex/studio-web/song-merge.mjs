// A song that two editors change at once. Each state of it holds the tracks of its
// file and the added parts. Tracks, parts and notes keep their IDs through a save,
// so what one editor changed can be put on what the other one saved. `base` is the
// state without the edits that were made here and never saved, where that is not the
// open file: to undo what came in, or what was saved, is not an edit. `lacking` is what
// `base` would be with the saves that were left out of the state, where there are any.
import { lacksChannel, neutralSound, partLane } from '../studio-performance.mjs'
import { clashes, meets, someMeet } from './note-edits.mjs'
import { keepStaves, sameScoreValue, sameSheet, storedSheet } from '../studio-sheet.mjs'
import { removedSourceNotes } from '../midi-source.mjs'

const placeFields = ['tick', 'duration', 'pitch'], noteFields = [...placeFields, 'velocity']
const soundFields = ['program', 'level', 'pan']
const audioFields = ['startFrame', 'endFrame', 'gainDb', 'fadeInFrames', 'fadeOutFrames']

const byId = items => new Map(items.map(item => [item.id, item]))
// A volume or pan that is not set is the neutral one, which a phrase file writes down.
const sameFields = (a, b, names, unset = neutralSound) => names.every(name => (a[name] ?? unset[name]) === (b[name] ?? unset[name]))
// A part without a sound of its own has that of its channel, whatever the file sets there.
const hasOwnSound = part => partLane(part) === part.id
const samePartFields = (a, b, names) => sameFields(a, b, names, hasOwnSound(a) && hasOwnSound(b) ? neutralSound : {})
const sameNotes = (a, b) => {
  if (a === b) return true
  const there = byId(b)
  return a.length === b.length && a.every(note => there.has(note.id) && sameFields(note, there.get(note.id), noteFields))
}
// Whether two states of a track or part hold the same. A save makes new objects of
// everything, and can put notes in another order.
const isSame = (a, b) => a === b || samePartFields(a, b, ['id', 'name', 'channel', ...soundFields])
  && sameFields(a.sound ?? {}, b.sound ?? {}, soundFields) && sameNotes(a.notes, b.notes)
const without = (item, names) => Object.fromEntries(Object.entries(item).filter(([name]) => !names.includes(name)))
// An item with these of its fields as in another one.
const withFields = (item, names, other) => names.length
  ? { ...without(item, names), ...Object.fromEntries(names.filter(name => other[name] !== undefined).map(name => [name, other[name]])) } : item
const withSound = (track, sound) => ({ ...without(track, ['sound']), ...(Object.keys(sound).length ? { sound } : {}) })
// A part made of two with a sound of their own has one too, also where nothing but neutral values is left of it.
const ownSoundOf = (part, one, other) => hasOwnSound(one) && hasOwnSound(other) && !hasOwnSound(part) ? { ...part, ...neutralSound } : part

// The merge of two editors' work: what was changed here from `was` to `now`, on what the
// other one `saved`. It always gives a result, and whether edits may go there is asked
// apart. What was `undone` here is no edit: it stays undone where the save leaves it
// alone, and where the save changed the same again the save counts. `undone` tells of a
// note whether it was edited since it came back, as it stays then for the edit.

const mergedFields = (was, now, saved, names, undone, same = sameFields) =>
  withFields(saved, names.filter(name => !same(now, was, [name]) && !(undone && !same(saved, was, [name]))), now)

const isChanged = (notes, note, names = noteFields) => !notes.has(note.id) || !sameFields(notes.get(note.id), note, names)

// A local tie changes the identity and the bytes of the release together.
// The original plays through the tie edit, but a duplicate made before
// saving takes its release directly from the merged note.
const sameRelease = (a, b) => a.off === b.off && sameScoreValue(a.release, b.release)
function mergedNote(was, now, saved) {
  const note = mergedFields(was, now, saved, noteFields)
  return sameRelease(was, now) ? note : withFields(note, ['off', 'release'], now)
}

// A note that either editor took away is gone, and one that either put in is there.
// A Keeper that gives a note another pitch or place takes it away and puts a new one in.
function mergedNotes(was, now, saved, undone) {
  if (now === was) return saved
  const before = byId(was), here = byId(now), there = byId(saved)
  // The save went on with a note that was undone. The rest of what it holds here goes with that.
  if (undone && was.some(note => isChanged(here, note) && isChanged(there, note))) {
    const staying = now.filter(note => !there.has(note.id) && undone(note))
    return staying.length ? [...saved, ...staying] : saved
  }
  return [...saved.flatMap(note => {
    // One put in here is there too after a save whose answer was lost. A later edit of it counts, and an undo of that does not.
    if (!before.has(note.id)) return [undone ? note : here.get(note.id) ?? note]
    return here.has(note.id) ? [mergedNote(before.get(note.id), here.get(note.id), note)] : []
  }), ...now.filter(note => !before.has(note.id) && !there.has(note.id))]
}

const mergedPart = (was, now, saved, undone) => ({ ...ownSoundOf(mergedFields(was, now, saved, ['name', ...soundFields], undone, samePartFields), now, saved),
  notes: mergedNotes(was.notes, now.notes, saved.notes, undone) })
const mergedTrack = (was, now, saved, undone) => ({ ...withSound(saved, mergedFields(was.sound ?? {}, now.sound ?? {}, saved.sound ?? {}, soundFields, undone)),
  notes: mergedNotes(was.notes, now.notes, saved.notes, undone) })

function mergedItems(base, mine, theirs, merged, undone) {
  const before = byId(base), here = byId(mine), there = byId(theirs)
  return [...theirs.flatMap(saved => {
    const was = before.get(saved.id), now = here.get(saved.id)
    // One that was added here is there too after a save whose answer was lost.
    if (!was) return [now && !undone ? merged({ ...saved, notes: [] }, now, saved, undone) : saved]
    if (now) return [now === was ? saved : merged(was, now, saved, undone && (note => undone(note, was.id)))]
    return isSame(was, saved) ? [] : [saved]
  }), ...mine.filter(({ id }) => !before.has(id) && !there.has(id))]
}

function chosenSheet(base, mine, theirs, undone) {
  return sameSheet(mine.sheet, base.sheet) || (undone && !sameSheet(theirs.sheet, base.sheet)) ? theirs.sheet : mine.sheet
}

function joined(base, mine, theirs, undone) {
  if (base.audioEdit) return { audioEdit: mergedFields(base.audioEdit, mine.audioEdit, theirs.audioEdit, audioFields, undone) }
  const tracks = mergedItems(base.tracks, mine.tracks, theirs.tracks, mergedTrack, undone)
  const parts = mergedItems(base.parts, mine.parts, theirs.parts, mergedPart, undone)
  const sheet = chosenSheet(base, mine, theirs, undone)
  return { tracks, parts, ...storedSheet(keepStaves(sheet, [...tracks, ...parts])) }
}

// The file with what is undone in both of two states, as it is in the second.
function undoneInBoth(file, one, other) {
  const values = (was, now, then, names, same = sameFields) => withFields(was, names.filter(name => !same(now, was, [name])), then)
  if (file.audioEdit) return { audioEdit: values(file.audioEdit, one.audioEdit, other.audioEdit, audioFields) }
  const each = (was, now, then, same, both) => {
    const [before, here, there] = [was, now, then].map(byId)
    return [...new Set([...before.keys(), ...there.keys()])].flatMap(id => {
      const [a, b, c] = [before, here, there].map(items => items.get(id))
      if (a && b ? same(a, b) : a === b) return a ?? []
      return (a && b && c ? both(a, b, c) : c) ?? []
    })
  }
  const notes = (was, now, then) => each(was.notes, now.notes, then.notes, (a, b) => sameFields(a, b, noteFields),
    (a, b, c) => values(a, b, c, noteFields))
  return { ...storedSheet(sameSheet(one.sheet, file.sheet) ? file.sheet : other.sheet),
    tracks: each(file.tracks, one.tracks, other.tracks, isSame, (was, now, then) =>
    ({ ...withSound(was, values(was.sound ?? {}, now.sound ?? {}, then.sound ?? {}, soundFields)), notes: notes(was, now, then) })),
  parts: each(file.parts, one.parts, other.parts, isSame, (was, now, then) =>
    ({ ...ownSoundOf(values(was, now, then, ['name', ...soundFields], samePartFields), was, then), notes: notes(was, now, then) })) }
}

function areSame(items, others) {
  const there = byId(others)
  return items.length === others.length && items.every(item => there.has(item.id) && isSame(item, there.get(item.id)))
}
export const isSameState = (a, b) => a === b || (a.audioEdit ? sameFields(a.audioEdit, b.audioEdit, audioFields)
  : sameSheet(a.sheet, b.sheet) && areSame(a.tracks, b.tracks) && areSame(a.parts, b.parts))

// Whether edits of notes go together with a save. A change of a note that is gone there
// would be lost unseen. And where both took one away, what each put in its place would
// sound at once, unless both put the same there.
function notesGoTogether(was, now, saved) {
  if (now === was) return true
  const before = byId(was), here = byId(now), there = byId(saved)
  if (was.some(note => !there.has(note.id) && here.has(note.id) && isChanged(here, note))) return false
  const gone = was.filter(({ id }) => !here.has(id) && !there.has(id))
  const put = [[now, there], [saved, here]].map(([notes, others]) => notes.filter(note => isChanged(others, note, placeFields)))
  const isFilled = (notes, place) => notes.some(note => meets(note, place) && !(before.has(note.id) && meets(before.get(note.id), place)))
  // Most often one of them has put nothing there, and that is quick to tell.
  return !put.every(notes => someMeet(notes, gone)) || !gone.some(place => put.every(notes => isFilled(notes, place)))
}

// Joining edits to a saved change of time would put them on the wrong
// beat. Undoing that save is also a change of time for incoming notes.
function conflictingTime(base, mine, theirs) {
  const changed = state => !sameScoreValue(state.sheet?.clock ?? null, base.sheet?.clock ?? null) ||
    (state.sheet?.clock && state.sheet.endTick !== base.sheet?.endTick)
  return (changed(mine) || changed(theirs)) &&
    !isSameState(mine, base) && !isSameState(theirs, base) && !isSameState(mine, theirs)
}

// Whether edits go together with a save. Different ones of one recording do not, nor do they where
// one editor took a track or part away and the other went on with it.
function goTogether(base, mine, theirs) {
  if (base.audioEdit) return isSameState(mine, base) || isSameState(theirs, base)
  if (conflictingTime(base, mine, theirs)) return false
  if (!sameSheet(mine.sheet, theirs.sheet) && !sameSheet(base.sheet, mine.sheet) && !sameSheet(base.sheet, theirs.sheet)) return false
  return ['tracks', 'parts'].every(key => {
    const here = byId(mine[key]), there = byId(theirs[key])
    return base[key].every(was => {
      const now = here.get(was.id), saved = there.get(was.id)
      return now && saved ? notesGoTogether(was.notes, now.notes, saved.notes) : isSame(was, now ?? saved ?? was)
    })
  })
}

// What has no room in a song beside the save: the track or part that it is in, and whether it was undone. It is
// in `base` then, and otherwise it is an edit.
function* misfits(song, file, undone, base, saved, { tracks, parts }) {
  const [before, mine, back, there] = [file, undone, base, saved].map(itemsOf)
  // The save put a note where ones came back that it has not and that nobody edited since. It counts, as one that went on with them.
  const isRetaken = ({ id, notes }) => {
    const was = before.get(id), here = mine.get(id), theirs = there.get(id)
    if (!was || !here || !theirs || here.notes === was.notes || theirs.notes === was.notes) return false
    const old = byId(was.notes), came = item => byId(item.notes.filter(note => !old.has(note.id) || !sameFields(note, old.get(note.id), ['tick', 'duration'])))
    const [returned, fresh] = [here, theirs].map(came)
    return someMeet(notes.filter(note => !fresh.has(note.id) && !isChanged(returned, note)), notes.filter(note => fresh.has(note.id) && !returned.has(note.id)))
  }
  function* crowded(item, laneOf, rest) {
    const { id } = item, kept = there.get(id), came = back.get(id)
    if (item === kept) return
    // A new part brings all of its notes, and so does one whose sound takes it to another lane.
    const isInLane = kept && laneOf(kept) === laneOf(item), was = { ...item, notes: isInLane ? kept.notes : [] }
    if (item.notes === was.notes) return
    if (isRetaken(item)) yield { id, wasUndone: true }
    const old = byId(was.notes), here = byId(item.notes)
    const changes = [...item.notes.filter(note => note !== old.get(note.id)).map(note => [old.get(note.id), note]),
      ...was.notes.filter(note => !here.has(note.id)).map(note => [note, undefined])]
    const isLaneUndone = came && !isInLane && laneOf(came) === laneOf(item), [inBase, inSave] = [came, kept].map(state => byId(state?.notes ?? []))
    // Without a note that the save has not, an edit of that would be lost. Of another one only the place gives way.
    const isUndone = note => {
      const one = inBase.get(note.id), other = inSave.get(note.id)
      return one && other ? placeFields.some(name => note[name] === one[name] && one[name] !== other[name]) : note === one
    }
    for (const { note } of clashes(rest(was), was, changes)) yield { id, wasUndone: isLaneUndone || isUndone(note) }
  }
  for (const [index, track] of tracks.entries()) yield* crowded(track, () => 0, was => ({ tracks: tracks.with(index, was), parts }))
  for (const [index, part] of parts.entries()) {
    if (lacksChannel(song, parts.toSpliced(index, 1), part)) yield { id: part.id, wasUndone: back.has(part.id) && !there.has(part.id) }
    yield* crowded(part, partLane, was => ({ tracks, parts: parts.with(index, was) }))
  }
}

const nothing = () => false
// Tells of a note whether it came back, so that the file lacks it, and was edited since, from `from` to `here`.
function editedSince(file, from, here) {
  if (file.audioEdit) return nothing
  const before = itemsOf(file), after = itemsOf(here)
  const edited = new Map([...itemsOf(from).values()].flatMap(({ id, notes }) => {
    const now = after.get(id)?.notes ?? notes
    if (now === notes) return []
    const inFile = byId(before.get(id)?.notes ?? []), left = byId(now)
    return [[id, byId(notes.filter(note => !inFile.has(note.id) && left.has(note.id) && isChanged(left, note)))]]
  }))
  return (note, id) => !!edited.get(id)?.has(note.id)
}

// Undone things as in the file for one track or part: its notes, or the rest where those are so already.
function asInFile(file, isEdited, undone, id) {
  const was = itemsOf(file).get(id)
  const change = item => {
    if (item.id !== id) return item
    if (!was) return []
    const notes = [...was.notes, ...item.notes.filter(note => isEdited(note, id))]
    return sameNotes(item.notes, notes) ? { ...was, notes } : { ...item, notes }
  }
  return { ...storedSheet(undone.sheet), tracks: undone.tracks.flatMap(change), parts: undone.parts.flatMap(change) }
}

// What can stay undone where `next` is what will be seen: all of it, `undone` itself, or it without the
// first that has no room beside the save. Undefined where only edits have none.
function roomFor(song, file, isEdited, undone, base, saved, next) {
  if (next.audioEdit) {
    // A range and the fades in it can be of two edits that do not fit. The volume goes with any.
    const { startFrame, endFrame, fadeInFrames, fadeOutFrames } = next.audioEdit
    return Math.max(1, fadeInFrames, fadeOutFrames) <= endFrame - startFrame ? undone
      : { audioEdit: { ...file.audioEdit, gainDb: undone.audioEdit.gainDb } }
  }
  // Each editor can take away the part that the other left. A phrase file needs one.
  if (song.kind === 'phrase' && !next.parts.length) return { ...storedSheet(undone.sheet), tracks: undone.tracks, parts: file.parts }
  let isRoom = true
  for (const { id, wasUndone } of misfits(song, file, undone, base, saved, next)) {
    if (wasUndone) return asInFile(file, isEdited, undone, id)
    isRoom = false
  }
  return isRoom ? undone : undefined
}

// A state that holds the same as the open file is that file, and `base` is left out where it is.
// What the state has as in the file is no edit. Where `base` has, the state lacks nothing.
function settled({ base, lacking, ...state }, saved) {
  if (isSameState(state, saved)) return saved
  const undone = undoneInBoth(saved, state, base), whole = lacking && undoneInBoth(saved, undone, lacking)
  if (isSameState(undone, saved)) return state
  return { ...state, base: undone, ...(whole && !isSameState(whole, undone) && { lacking: whole }) }
}

// The same track or part, with other IDs for some of its notes.
const renamed = (item, ids) => !ids?.size || !item.notes.some(note => ids.has(note.id)) ? item
  : { ...item, notes: item.notes.map(note => ids.has(note.id) ? { ...note, id: ids.get(note.id) } : note) }
function renamedSheet(sheet, ids) {
  if (!sheet?.staves.length) return storedSheet(sheet)
  return { sheet: { ...sheet, staves: sheet.staves.map(staff => ({ ...staff,
    positions: staff.positions.map(position => ({ ...position, id: ids.get(staff.id)?.get(position.id) ?? position.id })),
  })) } }
}
const itemsOf = ({ tracks, parts }) => byId([...tracks, ...parts])

// Which note that a save put in is which one here, for as many of them as can be. One is known by what it
// is now, and by what it was before where more are known so. Gives the ID there of each that is known.
function known(now, before, put) {
  const valuesOf = note => noteFields.map(name => note[name]).join()
  // Of notes with the same values any is as good, so what counts is how many of them have a place there.
  const places = Map.groupBy(put, valuesOf), takers = new Map([...places.keys()].map(value => [value, new Set()])), values = new Map()
  const isFull = value => takers.get(value).size === places.get(value).length
  for (const note of [...now, ...before]) {
    const value = valuesOf(note)
    if (places.has(value)) values.set(note.id, new Set(values.get(note.id)).add(value))
  }
  for (const note of now) {
    const value = valuesOf(note)
    if (places.has(value) && !isFull(value)) takers.get(value).add(note.id)
  }
  const isKnown = new Set([...takers.values()].flatMap(ids => [...ids]))
  for (const [id, own] of values) {
    if (isKnown.has(id)) continue
    // The values that can get a place free: who would take it, and which one that would leave for it.
    const ways = new Map([...own].map(value => [value, { taker: id }]))
    let place
    for (const value of ways.keys()) {
      if (!isFull(value)) { place = value; break }
      for (const taker of takers.get(value)) for (const other of values.get(taker)) if (!ways.has(other)) ways.set(other, { taker, left: value })
    }
    while (place !== undefined) {
      const { taker, left } = ways.get(place)
      takers.get(left)?.delete(taker)
      takers.get(place).add(taker)
      place = left
    }
  }
  return new Map([...takers].flatMap(([value, ids]) => Array.from(ids, (id, index) => [id, places.get(value)[index].id])))
}

// Gives the notes of a state the IDs that they have in `saved`, where that has put in what is
// here already: a note that was taken away there and came back, or one that both put in.
function recognizing(file, saved, onRename) {
  if (file.audioEdit) return state => state
  const before = itemsOf(file), fresh = [...itemsOf(saved).values()].flatMap(({ id, notes }) => {
    const old = byId(before.get(id)?.notes ?? []), put = byId(notes.filter(note => !old.has(note.id)))
    return put.size ? [{ id, old, put }] : []
  })
  const idsOf = (from, here) => new Map(fresh.map(({ id, old, put }) => {
    const states = [here, from].map(items => items.get(id)?.notes ?? []), taken = byId(states.flat())
    const unknown = notes => notes.filter(note => !old.has(note.id) && !put.has(note.id))
    return [id, known(...states.map(unknown), [...put.values()].filter(note => !taken.has(note.id)))]
  }))
  return state => {
    if (!fresh.length) return state
    const ids = idsOf(itemsOf(state.base ?? file), itemsOf(state))
    onRename?.(ids)
    const named = ({ tracks, parts, sheet }) => ({ ...renamedSheet(sheet, ids), tracks: tracks.map(track => renamed(track, ids.get(track.id))), parts: parts.map(part => renamed(part, ids.get(part.id))) })
    return { ...state, ...named(state), ...(state.base && { base: named(state.base) }), ...(state.lacking && { lacking: named(state.lacking) }) }
  }
}

// Tying two MIDI notes retains the second release, including its track
// and order. Keep the operation when an unrelated save arrives. If a
// participant itself changed, only the musician can reconcile the edits.
function withLocalTies(here, file, saved, merged) {
  const checkpoint = here.sourceTie
  if (!checkpoint || merged === saved) return merged
  const touched = new Set(checkpoint.edits.flatMap(e => e.nextId ? [e.id, e.nextId] : [e.id]))
  const selected = state => state.tracks.flatMap(t => t.notes.filter(n => touched.has(n.id)))
  const before = selected(file), after = selected(saved)
  if (!sameNotes(before, after)) return undefined
  const latest = byId(after)
  if (before.some(note => !sameRelease(note, latest.get(note.id)))) return undefined
  const tracks = mergedItems(file.tracks, checkpoint.tracks, saved.tracks, mergedTrack)
  return { ...merged, sourceTie: { edits: checkpoint.edits, tracks } }
}

// What a state of the song becomes when another editor turns `file` into `saved`: the save,
// without what is undone in the state, and with the edits of the state on top. Undefined
// where the edits do not go together with the save. If the save has begun to wait in the state
// `waited`, only what is undone since then too stays undone, and nothing is left out any more.
export function takenIn(song, file, state, saved, waited) {
  const recognize = recognizing(file, saved), here = recognize(state), from = here.base ?? file
  const lacking = waited ? undefined : here.lacking, whole = ({ base = file, lacking = base }) => lacking, isEdited = editedSince(file, from, here)
  for (let undone = waited ? undoneInBoth(file, whole(here), whole(recognize(waited))) : from;;) {
    if (conflictingTime(file, undone, saved)) return undefined
    const base = joined(file, undone, saved, isEdited), isThere = isSameState(here, base)
    if (!sameSheet(base.sheet, chosenSheet(file, undone, saved, isEdited))) return undefined
    if (!isThere && !goTogether(from, here, base)) return undefined
    const next = isThere ? base : joined(from, here, base)
    // A removed, unplayable or double-booked string can invalidate an
    // explicit choice even when neither editor changed the same note.
    if (!sameSheet(next.sheet, chosenSheet(from, here, base))) return undefined
    const left = roomFor(song, file, isEdited, undone, base, saved, next)
    if (left === undone) {
      const merged = settled({ ...next, base, lacking: lacking && joined(file, lacking, saved, nothing) }, saved)
      return withLocalTies(here, file, saved, merged)
    }
    // What has no room is an edit.
    if (!left || isSameState(left, undone)) return undefined
    undone = left
  }
}

// Undo and redo go by steps, functions that give the state they lead to. A save changes
// where every step leads, and each is worked out only when it is taken, so that a long
// history does not hold the page up. The dashboard keeps the steps when it closes the page.
// They are made here, where they cannot keep the page itself in memory, and hold no song
// with its whole file.
// A pasted or inserted bar can leave the very same meter and tick bounds
// at an address that now contains a different bar. Keep the edit's intent
// when a save rewrites the steps, without materializing their states.
const historyStep = (read, { movesBars = false } = {}) => Object.assign(read, { movesBars })
export const stepTo = (state, edit) => historyStep(() => state, edit)
const changedSteps = (steps, change) => steps.map(step => historyStep(() => change(step()), step))

// Makes a state from before a save turned `file` into `saved` one to go to. A note that
// the file no longer holds needs a fresh ID unless its original MIDI pair
// is still available in the backing file.
function restoring({ kind, midi }, file, saved, onRename) {
  if (kind === 'audio') return state => settled(state, saved)
  const recognize = recognizing(file, saved, onRename), there = itemsOf(saved)
  const removed = midi && (kind === 'midi' || kind === 'dawproject') ? removedSourceNotes(midi) : null
  const source = byId(file.tracks)
  const lost = new Map([...itemsOf(file).values()].map(({ id, notes }) => {
    const kept = byId(there.get(id)?.notes ?? [])
    const canRestore = note => source.has(id) && removed?.attacks.has(note.id) && removed.releases.has(note.off)
    const missing = notes.filter(note => !kept.has(note.id) && !canRestore(note))
    return [id, new Map(missing.map(note => [note.id, 'new:' + crypto.randomUUID()]))]
  }))
  // An inactive version can still own one of the removed notes. Carry
  // its membership along with the same ID mapping as the undo steps.
  onRename?.(lost)
  // Most states share most of their tracks.
  const done = new WeakMap()
  const restoredItem = item => {
    if (!done.has(item)) done.set(item, renamed(item, lost.get(item.id)))
    return done.get(item)
  }
  const restored = ({ tracks, parts, sheet }) => ({ ...renamedSheet(sheet, lost), tracks: tracks.map(restoredItem), parts: parts.map(restoredItem) })
  return state => {
    const { base, lacking, ...here } = recognize(state)
    return settled({ ...restored(here), base: restored(base), lacking: lacking && restored(lacking) }, saved)
  }
}

// The history after a save from elsewhere turned `file` into `saved`. A state that was undone
// is put on top of it, as `takenIn` does. Where the two do not go together it stays in place
// of the save, which it lacks then.
export function stepsOnTop({ past, future }, song, file, saved, onRename) {
  const { id, kind } = song
  const restored = restoring(song, file, saved, onRename), recognize = recognizing(file, saved, onRename)
  const leaving = state => {
    const { base = file, lacking = base, ...here } = recognize(state)
    return restored({ ...here, base, lacking: joined(file, lacking, saved, nothing) })
  }
  return { past: changedSteps(past, state => restored({ base: file, ...state })),
    future: changedSteps(future, state => takenIn({ id, kind }, file, state, saved) ?? leaving(state)) }
}

// The history after a save made here turned `file` into `saved`, which is what `mine` holds.
// The edits in it are edits no more: an earlier state has no others, and a later one has them
// in its `base`. What `mine` lacked is not in the file any more, and no state lacks it.
export function stepsAfterSave({ past, future }, song, file, saved, mine, onRename) {
  const restored = restoring(song, file, saved, onRename), from = mine.base ?? file, whole = mine.lacking ?? from
  return { past: changedSteps(past, ({ base, lacking, ...state }) => restored({ ...state, base: state,
    lacking: lacking && joined(whole, from, joined(base, state, lacking)) })),
  future: changedSteps(future, ({ base = file, lacking, ...state }) => restored({ ...state, base: joined(from, mine, base),
    lacking: lacking && joined(whole, mine, lacking) })) }
}

// The tracks and parts that two states of a song do not have alike.
export function changedTracks(base, theirs) {
  const before = byId([...base.tracks, ...base.parts]), after = [...theirs.tracks, ...theirs.parts], there = byId(after)
  return [...after.filter(track => !before.has(track.id) || !isSame(track, before.get(track.id))), ...[...before.values()].filter(({ id }) => !there.has(id))]
}
