// Edits of one or many notes of a track. Notes are never changed in place: an
// edit pairs each note with the one it becomes, and a new note with undefined.
const clamp = (value, low, high) => Math.min(high, Math.max(low, value))
const endOf = note => note.tick + note.duration
// MIDI knows a sounding note by its port, channel and key. Notes of an added
// part name neither port nor channel.
const keyOf = (note, channel) => [note.port ?? 0, note.channel ?? channel, note.pitch].join(' ')

function byKey(tracks) {
  const keys = new Map()
  for (const track of tracks) for (const note of track.notes) {
    const key = keyOf(note, track.channel)
    if (!keys.has(key)) keys.set(key, [])
    keys.get(key).push(note)
  }
  return keys
}

// Whether edits make two notes of one key sound at once, where one key release
// would end both. A song can come with such notes: only the time a note newly
// takes counts, and the one struck first must still end first, as a release says
// only its key. Notes that move together stay as they are to each other.
export function editOverlaps(tracks, changes, channel) {
  const edited = new Map(changes.filter(([before]) => before))
  const after = byKey(tracks.map(track => ({ ...track, notes: track.notes.map(note => edited.get(note) ?? note) }))
    .concat({ channel, notes: changes.filter(([before]) => !before).map(([, note]) => note) }))
  const origin = new Map(changes.map(([before, note]) => [note, before]))
  const moves = (from, to) => [to.tick - from.tick, to.pitch - from.pitch, to.duration - from.duration]
  const together = (from, to, other) => {
    const [tick, pitch, length] = moves(from, to), [otherTick, otherPitch, otherLength] = moves(origin.get(other) ?? other, other)
    return tick === otherTick && pitch === otherPitch && length === 0 && otherLength === 0
  }
  const share = (other, from, until) => from < until && other.tick < until && endOf(other) > from
  const inTime = ([before, note]) => !before || note.tick !== before.tick || note.duration !== before.duration || note.pitch !== before.pitch
  return changes.filter(inTime).some(([before, note]) => after.get(keyOf(note, channel)).some(other => {
    if (other === note || other.duration === 0 || !share(other, note.tick, endOf(note)) || before && together(before, note, other)) return false
    if (!before || keyOf(before, channel) !== keyOf(note, channel)) return true
    return (note.tick - other.tick) * (endOf(note) - endOf(other)) <= 0
      || share(other, note.tick, Math.min(before.tick, endOf(note))) || share(other, Math.max(note.tick, endOf(before)), endOf(note))
  }))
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
export function quantized(tracks, notes, step, channel) {
  const chosen = new Set(notes), keys = byKey(tracks), edited = new Map()
  const now = note => edited.get(note) ?? note
  let stuck = 0
  for (const note of notes.toSorted((a, b) => a.tick - b.tick)) {
    const tick = Math.round(note.tick / step) * step
    if (tick === note.tick) continue
    const from = Math.min(tick, note.tick), until = Math.max(tick, note.tick)
    const inTheWay = keys.get(keyOf(note, channel)).some(other => {
      const { tick: start } = now(other)
      return other !== note && (start >= from && start <= until || !chosen.has(other) && start < tick && endOf(other) > tick)
    })
    if (inTheWay) stuck++
    else edited.set(note, { ...note, tick })
  }
  for (const lane of keys.values()) {
    lane.sort((a, b) => now(a).tick - now(b).tick)
    for (const [index, note] of lane.entries()) {
      const { tick, duration } = now(note), next = lane[index + 1] && now(lane[index + 1]).tick
      if (chosen.has(note) && next > tick && tick + duration > next) edited.set(note, { ...now(note), duration: next - tick })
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
