// Edits of one or many notes of a track, in a song of tracks and parts. Notes are
// never changed in place: an edit pairs each note with the one it becomes, a new
// note with undefined, and a removed one the other way round.
import { partLane, sourceLane } from '../studio-performance.mjs'
import { noteCandidates } from './note-index.mjs'

const clamp = (value, low, high) => Math.min(high, Math.max(low, value))
const endOf = note => note.tick + note.duration
// Whether two notes sound at one time. One of no length must not even touch another:
// which of the two a release at that tick ends would hang on the order of the file.
export const meets = (a, b) => a.duration && b.duration ? a.tick < endOf(b) && b.tick < endOf(a) : a.tick <= endOf(b) && b.tick <= endOf(a)

// Whether a note of one list sounds at one time with one of another.
export function someMeet(notes, others) {
  const lasting = [], inTime = [...notes.map(note => [note, 0]), ...others.map(note => [note, 1])].sort(([a], [b]) => a.tick - b.tick)
  return inTime.some(([note, side]) => {
    // The one that ends last meets whatever another before it does. Of two that end together it is the one of no length.
    const own = lasting[side], other = lasting[1 - side]
    if (!own || (endOf(note) - endOf(own) || own.duration - note.duration) > 0) lasting[side] = note
    return other && meets(other, note)
  })
}

export const portAt = (track, tick) => track.ports?.findLast(p => p.tick <= tick)?.port ?? 0

// Insertions follow all existing events at each endpoint. A temporary
// port change between them is fine if the release returns to the same key.
export function stepPortProblem(track, tick, duration) {
  return portAt(track, tick) === portAt(track, tick + duration)
    ? null : '음표 시작과 끝의 MIDI 포트가 다릅니다. 음가를 줄이거나 시작 박을 옮기세요.'
}

function laneIn({ parts }, track) {
  if (!parts.includes(track)) return sourceLane
  const lane = partLane(track)
  return () => lane
}
export function keyIn(song, track) {
  const laneOf = laneIn(song, track)
  return note => laneOf(note) + ' ' + note.pitch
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
// The notes of one key by their time, to look only at those that a note can meet, and the place of each in the list.
function byTime(notes) {
  const ordered = notes.toSorted((a, b) => a.tick - b.tick), places = new Map(notes.map((note, place) => [note, place])), ends = []
  for (const note of ordered) ends.push(Math.max(endOf(note), ends.at(-1) ?? 0))
  const findNear = (note, test) => {
    let count = 0, others = ordered.length
    while (count < others) {
      const middle = Math.floor((count + others) / 2)
      if (ordered[middle].tick <= endOf(note)) count = middle + 1
      else others = middle
    }
    // None of the first ones sounds longer than the last of their `ends`.
    while (count > 0 && ends[count - 1] >= note.tick) if (test(ordered[--count])) return ordered[count]
  }
  return { places, findNear }
}

// Whether edits make two notes of one key sound at once, where one key release
// would end both. A song can come with such notes: only the time a note newly
// takes counts, and the one struck first must also end first, as a release says
// only its key. Notes that move together stay as they are to each other. Gives
// each edited note that does, with one it meets.
export function* clashes(song, track, changes) {
  const moved = changes.filter(([before, note]) => note && (!before || note.tick !== before.tick ||
    note.duration !== before.duration || note.pitch !== before.pitch))
  if (!moved.length) return
  // A conflict must touch the time occupied by an edited note. Reuse the
  // roll's time index, including both endpoints for zero-length events.
  // On the edited track include the old positions too: replacements have
  // to keep their original order even when moved a long way across a song.
  let start = Infinity, end = 0, first = Infinity, last = 0
  for (const [before, note] of moved) {
    start = Math.min(start, note.tick)
    end = Math.max(end, endOf(note))
    if (before) {
      first = Math.min(first, before.tick)
      last = Math.max(last, before.tick)
    }
  }
  const nearby = noteCandidates(track.notes, Math.min(first, start), Math.max(last, end))
  const keyOf = keyIn(song, track), origin = new Map(changes.map(([before, note]) => [note, before]))
  const edited = new Map(changes.filter(([before]) => before)), added = changes.filter(([before]) => !before).map(([, note]) => note)
  const own = new Set([...nearby.map(note => edited.has(note) ? edited.get(note) : note), ...added].filter(Boolean))
  const after = byKey(song, other => other === track ? own : noteCandidates(other.notes, start, end)), ordered = new Map()
  const moves = (from, to) => [to.tick - from.tick, to.pitch - from.pitch, to.duration - from.duration]
  const together = (from, to, other) => {
    const [tick, pitch, length] = moves(from, to), [otherTick, otherPitch, otherLength] = moves(origin.get(other) ?? other, other)
    return tick === otherTick && pitch === otherPitch && length === 0 && otherLength === 0
  }
  const share = (other, from, until) => from < until && other.tick < until && endOf(other) > from
  const overlaps = ([before, note], places) => other => {
    if (other === note || !meets(other, note) || before && together(before, note, other)) return false
    if (!before || keyOf(before) !== keyOf(note)) return true
    const was = origin.get(other) ?? other
    // A release that comes to one of no length could end that.
    if (!(note.duration && other.duration) && !meets(was, before)) return true
    // Notes written twice are listed in the order of their releases.
    const [first, second] = (before.tick - was.tick || endOf(before) - endOf(was) || places.get(note) - places.get(other)) < 0 ? [note, other] : [other, note]
    // At one tick the order of the file decides, which a track knows only of its own notes.
    const order = (a, b, equalBefore) => a !== b ? Math.sign(a - b) : own.has(other) || equalBefore ? -1 : undefined
    const struck = order(first.tick, second.tick, before.tick === was.tick)
    return !struck || struck !== order(endOf(first), endOf(second), endOf(before) === endOf(was))
      || share(other, note.tick, Math.min(before.tick, endOf(note))) || share(other, Math.max(note.tick, endOf(before)), endOf(note))
  }
  for (const change of moved) {
    const [, note] = change, key = keyOf(note)
    if (!ordered.has(key)) ordered.set(key, byTime(after.get(key)))
    const { places, findNear } = ordered.get(key), other = findNear(note, overlaps(change, places))
    if (other) yield { note, other }
  }
}
export const editOverlaps = (song, track, changes) => clashes(song, track, changes).next().value

// The fretboard needs all occupied keys in one pass. Step entry needs the
// same ordering rule on just one pitch, including other tracks on its lane.
function* stepConflicts(song, track, step) {
  const lane = laneIn(song, track)(step), end = endOf(step)
  for (const other of [...song.tracks, ...song.parts]) {
    const laneOf = laneIn(song, other)
    for (const note of noteCandidates(other.notes, step.tick, end)) {
      if (step.pitch !== undefined && note.pitch !== step.pitch) continue
      // An inserted attack follows a zero-length event on its own track.
      const busy = note.duration > 0
        ? (note.tick <= step.tick ? endOf(note) > step.tick : note.tick < end)
        : (other === track ? step.tick < note.tick : step.tick <= note.tick) && note.tick <= end
      if (busy && laneOf(note) === lane) yield note
    }
  }
}
export function busyPitches(song, track, tick, duration) {
  const step = { tick, duration, channel: track.channel, port: portAt(track, tick) }
  const pitches = new Set()
  for (const note of stepConflicts(song, track, step)) pitches.add(note.pitch)
  return pitches
}
// A cursor can pass over a sounding note. A later attack must stay whole.
export function stepOccupancy(song, track, note) {
  let occupiedUntil = note.tick
  let laterAttack = false
  for (const other of stepConflicts(song, track, note)) {
    if (other.duration > 0 && other.tick <= note.tick) occupiedUntil = Math.max(occupiedUntil, endOf(other))
    else laterAttack = true
  }
  if (occupiedUntil > note.tick) return { kind: 'occupied', end: occupiedUntil }
  const reason = stepPortProblem(track, note.tick, note.duration)
  if (reason) return { kind: 'port', reason }
  return { kind: laterAttack ? 'overlap' : 'free' }
}

// Ties are checked on every single-note selection. Look for a candidate
// on the selected track first, then check for conflicts on its current lane.
export function tieTarget(song, track, first) {
  if (!first || first.duration <= 0) return null
  const end = endOf(first), key = keyIn(song, track), lane = key(first)
  const second = noteCandidates(track.notes, end, end).find(n => n.tick === end && n.duration > 0 && key(n) === lane)
  if (!second || !Number.isSafeInteger(endOf(second))) return null
  // An overlapping attack on this key would leave the intended release ambiguous.
  const overlaps = n => n !== first && n !== second && n.tick < endOf(second) && (endOf(n) > first.tick || n.tick === first.tick)
  for (const other of [...song.tracks, ...song.parts]) {
    const route = keyIn(song, other)
    if (noteCandidates(other.notes, first.tick, endOf(second)).some(n => overlaps(n) && route(n) === lane)) return null
  }
  return second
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
export function phraseOf(notes, ppq, beatAt, strings, joins) {
  const ordered = notes.toSorted((a, b) => a.tick - b.tick || b.duration - a.duration)
  const { start, ticks } = beatAt(ordered[0].tick), sounding = new Map(), phrase = []
  for (const { id, tick, duration, pitch, velocity, release } of ordered) {
    const at = tick - start, held = sounding.get(pitch)
    if (held?.tick === at) continue
    if (held) held.duration = Math.min(held.duration, at - held.tick)
    const note = { tick: at, duration, pitch, velocity, ...(release && { release }),
      ...(strings.has(id) && { string: strings.get(id) }), ...(joins.has(id) && { join: joins.get(id) }) }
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
