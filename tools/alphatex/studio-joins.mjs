// Slides, hammer-ons and pull-offs: notes that the fretting hand goes on to while the
// string still sounds. A note only says how it goes on. Where to follows from what is
// written next on its string, so moving or replacing that note keeps the two together.
import { unpicked } from './studio-dynamics.mjs'

const endOf = note => note.tick + note.duration

// The note that each joined one leads to. A performance can let go of a note a little
// before the next one. After a rest of more than a quarter the string is picked again.
export function linksOf(notes, fingers, joins, ppq) {
  const links = new Map()
  if (!joins.size) return links
  const lines = Map.groupBy(notes.filter(note => note.duration && fingers.has(note.id)), note => fingers.get(note.id).string)
  for (const line of lines.values()) {
    line.sort((a, b) => a.tick - b.tick)
    for (const [i, note] of line.entries()) {
      const kind = joins.get(note.id), next = line[i + 1]
      if (kind && next && next.pitch !== note.pitch && next.tick >= endOf(note) && next.tick - endOf(note) <= ppq)
        links.set(note.id, { kind, note: next })
    }
  }
  return links
}

// What is struck. A note at the end of a slide is not: the one before it goes on until
// there, and `bends` say when and how many semitones away from its own pitch.
export function strokesOf(notes, links, ppq) {
  const from = new Map(Array.from(links.values(), ({ kind, note }) => [note.id, kind]))
  return notes.flatMap(note => {
    const reached = from.get(note.id)
    if (reached === 'slide') return []
    const bends = []
    let last = note
    for (let link = links.get(last.id); link?.kind === 'slide'; link = links.get(last.id)) {
      const next = link.note, length = Math.min(last.duration, ppq) / 2
      bends.push({ from: Math.round(next.tick - length), until: next.tick, start: last.pitch - note.pitch, end: next.pitch - note.pitch })
      last = next
    }
    return [{ ...note, duration: endOf(last) - note.tick, bends,
      velocity: reached === 'hammer' ? unpicked(note.velocity) : note.velocity }]
  })
}
