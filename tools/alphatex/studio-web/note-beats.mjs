// The beats of one track, as somebody counts them who writes note by note. What is struck
// at one tick is a beat. It lasts until its notes end or something else is struck. What is
// left until then is a rest. An edit pairs each note with the one it becomes, as in note-edits.
const endOf = note => note.tick + note.duration
const lastEnd = notes => notes.reduce((end, note) => Math.max(end, endOf(note)), 0)

export const struckAt = (notes, tick) => notes.filter(note => note.tick === tick)
export const struckIn = (notes, startTick, endTick) => notes.filter(note => note.tick >= startTick && note.tick < endTick)
// What was struck last before a tick, however long ago.
export function struckBefore(notes, tick) {
  const last = notes.reduce((latest, note) => note.tick < tick ? Math.max(latest, note.tick) : latest, -1)
  return struckAt(notes, last)
}

// Keep the first attack fixed and the moving end last in pick order. Notes
// can be out of time order after a drag. A rest between attacks travels
// with the selection when it is copied, but takes no extra keystroke.
export function selectBeats(notes, anchor, focus, direction) {
  let next
  if (direction) {
    for (const { tick } of notes) {
      if ((tick - focus) * direction <= 0) continue
      if (next === undefined || (tick - next) * direction < 0) next = tick
    }
  }
  const end = next ?? focus
  const chosen = struckIn(notes, Math.min(anchor, end), Math.max(anchor, end) + 1)
  const order = end < anchor ? -1 : 1
  return chosen.sort((a, b) => order * (a.tick - b.tick)).map(note => note.id)
}

export const spanOf = notes => ({
  startTick: notes.reduce((start, note) => Math.min(start, note.tick), Infinity), endTick: lastEnd(notes),
})

// The beat that starts at a tick. A rest there lasts until the next note, or the end of the bar.
export function beatFrom(notes, tick, barEnd) {
  const struck = struckAt(notes, tick)
  const next = notes.reduce((first, note) => note.tick > tick ? Math.min(first, note.tick) : first, Infinity)
  return { startTick: tick, endTick: Math.min(next, struck.length ? Math.max(tick + 1, lastEnd(struck)) : barEnd) }
}
// The beat that ends at a tick: the notes struck last, or one step of the rest after them,
// which is what R puts in.
export function beatUntil(notes, tick, step) {
  const struck = struckBefore(notes, tick), end = lastEnd(struck)
  return { startTick: struck.length && end >= tick ? struck[0].tick : Math.max(0, end, tick - step), endTick: tick }
}

// Takes beats out of a bar. What follows in the bar closes up and the bar ends with a rest,
// so that the bars after it stay where they are.
export function withoutBeats(notes, { startTick, endTick }, barEnd) {
  const later = struckIn(notes, endTick, barEnd)
  return [...struckIn(notes, startTick, endTick).map(note => [note, undefined]),
    ...later.map(note => [note, { ...note, tick: note.tick - (endTick - startTick) }])]
}

// Makes room for a beat. What is struck from there on moves back, as far as the next rest
// takes it up. That can be in a later bar. Nothing moves when the bar has only a rest left.
export function withRoom(notes, tick, ticks, barEnd) {
  const later = notes.filter(note => note.tick >= tick).sort((a, b) => a.tick - b.tick), changes = []
  if (!later.length || later[0].tick >= barEnd) return changes
  let by = ticks, written = later[0].tick
  for (const note of later) {
    by = Math.max(0, by - Math.max(0, note.tick - written))
    if (!by) break
    changes.push([note, { ...note, tick: note.tick + by }])
    written = Math.max(written, endOf(note))
  }
  return changes
}
