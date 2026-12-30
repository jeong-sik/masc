// A musician's choice stays fixed for the entire note, even when the
// attack is later than the other notes that would use the same string.
import { linksOf } from '../studio-joins.mjs'
import { instrumentFor, joinsFor, playable, staffFor, stringsFor } from '../studio-sheet.mjs'

// Track edits and changes to tuning or pins replace immutable objects.
// Navigation and zoom keep them. Both views use one lazy assignment for
// the whole track, including notes that cross a page boundary.
export function scoreFretboard(sheet, track, previous) {
  const staff = staffFor(sheet, track)
  if (previous?.track === track && previous.staff === staff) return previous
  const instrument = instrumentFor(sheet, track)
  let positions, links
  const joins = joinsFor(sheet, track)
  return {
    track, staff, instrument, joins,
    stringed: !!staff || instrument.clef === 'treble8' || instrument.clef === 'bass8',
    positions() { return positions ??= fingersFor(track.notes, instrument, stringsFor(sheet, track)) },
    links(ppq) { return links ??= linksOf(track.notes, this.positions(), joins, ppq) },
  }
}

const endOf = note => note.tick + note.duration
export function fretAt(instrument, string, pitch) {
  return playable(instrument, string, pitch) ? pitch - instrument.tuning[string - 1] - instrument.capo : null
}

function reserved(starts, note) {
  if (!starts) return false
  let low = 0, high = starts.length
  while (low < high) {
    const mid = Math.floor((low + high) / 2)
    if (endOf(starts[mid]) <= note.tick) low = mid + 1
    else high = mid
  }
  return low < starts.length && starts[low].tick < endOf(note)
}

// In a passage of overlapping notes, a string free now may have been
// taken at the onset of a still-ringing note. Consider earlier fingerings
// too. Histories with the same release time on every ringing string have
// exactly the same future options. Keep the first (low fret) one.
function alternatives(group, count) {
  let plans = [{ until: Array(count).fill(0) }]
  for (const [i, { note, choices }] of group.entries()) {
    const next = new Map(), at = group[i + 1]?.note.tick ?? Infinity
    for (const plan of plans) {
      for (const finger of choices) {
        const index = finger.string - 1
        if (plan.until[index] > note.tick) continue
        const until = plan.until.slice()
        until[index] = endOf(note)
        const key = until.map(end => end <= at ? 0 : end).join(',')
        if (!next.has(key)) next.set(key, { until, note, finger, previous: plan })
      }
    }
    // A genuinely impossible attack remains unplaced. Never sacrifice an
    // earlier playable note just to make room for it.
    if (next.size) plans = [...next.values()]
  }
  return plans[0]
}

export function placeFingers(group, count, fingers) {
  const until = Array(count).fill(0)
  // Most phrases need only the first available position. Explore other
  // choices only for a connected passage where this leaves a note out.
  for (const { note, choices } of group) {
    const finger = choices.find(f => until[f.string - 1] <= note.tick)
    if (!finger) {
      if (until.every(end => end > note.tick)) continue
      for (const { note } of group) fingers.delete(note.id)
      for (let plan = alternatives(group, count); plan.note; plan = plan.previous)
        fingers.set(plan.note.id, plan.finger)
      return
    }
    until[finger.string - 1] = endOf(note)
    fingers.set(note.id, finger)
  }
}

export function fingersFor(notes, instrument, strings) {
  const fingers = new Map(), named = new Map()
  const ordered = notes.toSorted((a, b) => a.tick - b.tick || a.pitch - b.pitch)
  for (const note of ordered) {
    if (!strings.has(note.id)) continue
    const string = strings.get(note.id), fret = fretAt(instrument, string, note.pitch)
    const starts = named.get(string) ?? []
    if (fret === null || starts.length && endOf(starts.at(-1)) > note.tick) continue
    fingers.set(note.id, { string, fret })
    starts.push(note)
    named.set(string, starts)
  }
  const group = [], count = instrument.tuning.length
  let end = 0
  for (const note of ordered) {
    if (strings.has(note.id)) continue
    const choices = instrument.tuning.flatMap((_, index) => {
      const string = index + 1, fret = fretAt(instrument, string, note.pitch)
      return fret === null || reserved(named.get(string), note) ? [] : [{ string, fret }]
    }).sort((a, b) => a.fret - b.fret)
    if (!choices.length) continue
    if (group.length && end <= note.tick) {
      placeFingers(group, count, fingers)
      group.length = 0
    }
    group.push({ note, choices })
    end = Math.max(end, endOf(note))
  }
  placeFingers(group, count, fingers)
  return fingers
}
