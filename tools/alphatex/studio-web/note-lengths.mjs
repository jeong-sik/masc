// Lengths of notes in ticks. Written values come in halves of a whole note, each
// with an optional dot. A tie is not stored: a note that lasts over a beat or a
// bar line is one note, which the score draws tied.
const shortest = 64
const endOf = note => note.tick + note.duration
const wholeOf = ppq => ppq * 4

function dotted(ppq, ticks) {
  const plain = ticks * 2 / 3
  for (let value = 1; value <= shortest; value *= 2) if (wholeOf(ppq) / value === plain) return true
  return false
}
export const lengthSteps = {
  longer: (ppq, ticks) => ticks * 2,
  shorter: (ppq, ticks) => ticks / 2 < wholeOf(ppq) / shortest ? ticks : Math.round(ticks / 2),
  dot: (ppq, ticks) => Math.max(1, Math.round(dotted(ppq, ticks) ? ticks * 2 / 3 : ticks * 3 / 2)),
}

// The first beat after a note, where a tie would take it. `beatAt` gives the
// start and the length of the beat that a tick is in.
export function untilNextBeat(note, beatAt) {
  const { start, ticks } = beatAt(endOf(note))
  return Math.round(start + ticks) - note.tick
}

// Gives chosen notes another length. One string sounds one note at a time, and
// so does one key. A longer note therefore pushes the next note on its string or
// key, and with it what follows, as far as the next rest takes it up. Notes on
// other strings and keys that began before stay and sound along.
export function lengthened(notes, chosen, lengthOf, strings) {
  const wanted = new Map(chosen.map(note => [note.id, lengthOf(note)])), changes = [], free = new Map()
  const lanesOf = note => ['key ' + note.pitch, ...(strings.has(note.id) ? ['string ' + strings.get(note.id)] : [])]
  const ordered = notes.toSorted((a, b) => a.tick - b.tick)
  let later = 0, written = 0, pushed = 0
  for (let index = 0; index < ordered.length;) {
    const { tick } = ordered[index]
    let next = index
    while (next < ordered.length && ordered[next].tick === tick) next++
    const together = ordered.slice(index, next)
    index = next
    later = Math.max(0, later - Math.max(0, tick - written))
    for (const note of together) for (const lane of lanesOf(note)) later = Math.max(later, (free.get(lane) ?? 0) - tick)
    for (const note of together) {
      const duration = wanted.get(note.id) ?? note.duration, moved = { ...note, tick: tick + later, duration }
      if (duration > note.duration) for (const lane of lanesOf(note)) free.set(lane, Math.max(free.get(lane) ?? 0, endOf(moved)))
      if (later || duration !== note.duration) changes.push([note, moved])
      if (later && !wanted.has(note.id)) pushed++
      written = Math.max(written, endOf(note))
    }
  }
  return { changes, pushed }
}
