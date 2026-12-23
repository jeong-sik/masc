// Edits of one or many notes of a track, in a song of tracks and parts. Notes are
// never changed in place: an edit pairs each note with the one it becomes, a new
// note with undefined, and a removed one the other way round.
import { partLane, sourceLane } from '../studio-performance.mjs'

const clamp = (value, low, high) => Math.min(high, Math.max(low, value))
const endOf = note => note.tick + note.duration

function keyIn({ parts }, track) {
  const lane = parts.includes(track) ? partLane(track) : undefined
  return note => (lane ?? sourceLane(note)) + ' ' + note.pitch
}
function byKey(song, notesOf = track => track.notes) {
  const keys = new Map()
  for (const track of [...song.tracks, ...song.parts]) {
    const keyOf = keyIn(song, track)
    for (const note of notesOf(track)) {
      const key = keyOf(note)
      if (!keys.has(key)) keys.set(key, [])
      keys.get(key).push(note)
    }
  }
  return keys
}
// The notes of a song that sound on the same key as a note of the track.
function onKey(song, track, note) {
  const key = keyIn(song, track)(note)
  return [...song.tracks, ...song.parts].flatMap(other => {
    const keyOf = keyIn(song, other)
    return other.notes.filter(n => n.pitch === note.pitch && keyOf(n) === key)
  })
}

// Whether edits make two notes of one key sound at once, where one key release
// would end both. A song can come with such notes: only the time a note newly
// takes counts, and the one struck first must also end first, as a release says
// only its key. Notes that move together stay as they are to each other. Returns
// the first edited note that does, with the note it meets.
export function editOverlaps(song, track, changes) {
  const keyOf = keyIn(song, track), origin = new Map(changes.map(([before, note]) => [note, before]))
  const edited = new Map(changes.filter(([before]) => before)), added = changes.filter(([before]) => !before).map(([, note]) => note)
  const own = new Set([...track.notes.map(note => edited.has(note) ? edited.get(note) : note), ...added].filter(Boolean))
  const after = byKey(song, other => other === track ? own : other.notes)
  const moves = (from, to) => [to.tick - from.tick, to.pitch - from.pitch, to.duration - from.duration]
  const together = (from, to, other) => {
    const [tick, pitch, length] = moves(from, to), [otherTick, otherPitch, otherLength] = moves(origin.get(other) ?? other, other)
    return tick === otherTick && pitch === otherPitch && length === 0 && otherLength === 0
  }
  // A note of no length must not even touch another: which of the two a release
  // at that tick ends would hang on the order of the file.
  const meets = (a, b) => a.duration && b.duration ? a.tick < endOf(b) && b.tick < endOf(a) : a.tick <= endOf(b) && b.tick <= endOf(a)
  const share = (other, from, until) => from < until && other.tick < until && endOf(other) > from
  const inTime = ([before, note]) => note && (!before || note.tick !== before.tick || note.duration !== before.duration || note.pitch !== before.pitch)
  const overlaps = ([before, note]) => (other, place, sameKey) => {
    if (other === note || !meets(other, note) || before && together(before, note, other)) return false
    if (!before || keyOf(before) !== keyOf(note)) return true
    const was = origin.get(other) ?? other
    // Notes written twice are listed in the order of their releases.
    const [first, second] = (before.tick - was.tick || endOf(before) - endOf(was) || sameKey.indexOf(note) - place) < 0 ? [note, other] : [other, note]
    // At one tick the order of the file decides, which a track knows only of its own notes.
    const order = (a, b, equalBefore) => a !== b ? Math.sign(a - b) : own.has(other) || equalBefore ? -1 : undefined
    const struck = order(first.tick, second.tick, before.tick === was.tick)
    return !struck || struck !== order(endOf(first), endOf(second), endOf(before) === endOf(was))
      || share(other, note.tick, Math.min(before.tick, endOf(note))) || share(other, Math.max(note.tick, endOf(before)), endOf(note))
  }
  for (const change of changes.filter(inTime)) {
    const [, note] = change, other = after.get(keyOf(note)).find(overlaps(change))
    if (other) return { note, other }
  }
}

// Whether a step has room for a note. A cursor on a sounding note can pass over
// it; a later attack inside the step must stay whole.
export function stepOccupancy(song, track, note) {
  let occupiedUntil = note.tick
  let laterAttack = false
  for (const other of onKey(song, track, note)) {
    if (other.duration <= 0) laterAttack ||= note.tick < other.tick && other.tick <= endOf(note)
    else if (other.tick <= note.tick && note.tick < endOf(other)) occupiedUntil = Math.max(occupiedUntil, endOf(other))
    else if (note.tick < other.tick && other.tick < endOf(note)) laterAttack = true
  }
  if (occupiedUntil > note.tick) return { kind: 'occupied', end: occupiedUntil }
  return { kind: laterAttack ? 'overlap' : 'free' }
}

// The note of the track that a tie would join to this one.
export function tieTarget(song, track, first) {
  if (!first || first.duration <= 0) return null
  const end = endOf(first), here = onKey(song, track, first), own = new Set(track.notes)
  const second = here.find(n => n.tick === end && n.duration > 0 && own.has(n))
  if (!second || !Number.isSafeInteger(endOf(second))) return null
  // An overlapping attack on this key would leave the intended release ambiguous.
  const overlaps = n => n !== first && n !== second && n.tick < endOf(second) && (endOf(n) > first.tick || n.tick === first.tick)
  return here.some(overlaps) ? null : second
}

// Moves, stretches or strengthens notes together. They go no further than the
// outermost of them can, so they keep their places to each other. None gets
// shorter than `shortest` that was not.
export function shifted(notes, { tick = 0, pitch = 0, duration = 0, velocity = 0 }, shortest) {
  let first = Infinity, low = 127, high = 0
  for (const note of notes) {
    first = Math.min(first, note.tick)
    low = Math.min(low, note.pitch)
    high = Math.max(high, note.pitch)
  }
  const later = Math.max(tick, -first), higher = clamp(pitch, -low, 127 - high)
  return note => ({ ...note, tick: note.tick + later, pitch: note.pitch + higher,
    duration: Math.max(Math.min(note.duration, shortest), note.duration + duration),
    velocity: clamp(note.velocity + velocity, 1, 127) })
}

// Moves the starts of notes to the grid, in playing order. Strikes of one key
// neither swap nor fall together: a note with another of its key in the way
// stays, and is counted. One that would run into the next of its key ends there.
export function quantized(song, track, notes, step) {
  const chosen = new Set(notes), keys = byKey(song), keyOf = keyIn(song, track), edited = new Map()
  const now = note => edited.get(note) ?? note
  let stuck = 0
  for (const note of notes.toSorted((a, b) => a.tick - b.tick)) {
    const tick = Math.round(note.tick / step) * step
    if (tick === note.tick) continue
    const from = Math.min(tick, note.tick), until = Math.max(tick, note.tick)
    const inTheWay = keys.get(keyOf(note)).some(other => {
      const { tick: start } = now(other)
      return other !== note && (start >= from && start <= until || !chosen.has(other) && start < tick && endOf(other) > tick)
    })
    if (inTheWay) stuck++
    else edited.set(note, { ...note, tick })
  }
  // From the last strike of each key back. Notes that ran together before may
  // still do so, but the one struck first must not end after the other.
  for (const sameKey of keys.values()) {
    let strike = { tick: Infinity, end: Infinity }, next
    for (const note of sameKey.toSorted((a, b) => now(b).tick - now(a).tick)) {
      const { tick } = now(note), moved = tick !== note.tick
      if (tick < strike.tick) [strike, next] = [{ tick, end: Infinity, moved: false }, strike]
      const until = moved || next.moved ? next.tick : next.end
      if (chosen.has(note) && endOf(now(note)) > until) edited.set(note, { ...now(note), duration: until - tick })
      strike.moved ||= moved
      strike.end = Math.min(strike.end, endOf(now(note)))
    }
  }
  return { changes: [...edited], stuck }
}

// Notes to put elsewhere, counted from the beat the first one starts in, and
// the whole beats they fill. The copy plays on one channel, so a key struck
// again while it sounds ends there.
export function phraseOf(notes, ppq, beatAt) {
  const ordered = notes.toSorted((a, b) => a.tick - b.tick || b.duration - a.duration)
  const { start, ticks } = beatAt(ordered[0].tick), sounding = new Map(), phrase = []
  for (const { tick, duration, pitch, velocity } of ordered) {
    const at = tick - start, held = sounding.get(pitch)
    if (held?.tick === at) continue
    if (held) held.duration = Math.min(held.duration, at - held.tick)
    const note = { tick: at, duration, pitch, velocity }
    sounding.set(pitch, note)
    phrase.push(note)
  }
  const end = phrase.reduce((last, note) => Math.max(last, endOf(note)), 0)
  return { ppq, start, notes: phrase, length: Math.ceil(end / ticks) * ticks }
}

// The notes of a phrase in a song that may count other ticks to a quarter.
export function placed(phrase, at, ppq) {
  const to = tick => Math.round(at + tick * ppq / phrase.ppq)
  return phrase.notes.map(note => ({ ...note, tick: to(note.tick), duration: Math.max(1, to(endOf(note)) - to(note.tick)) }))
}
