// Which notes take a slide or a hammer when a musician asks for one, and the strings
// that they need for it.
import { playable } from '../studio-sheet.mjs'

const endOf = note => note.tick + note.duration

const byPitch = (a, b) => a.pitch - b.pitch

// The note that `note` can lead to, with the string for both. Only what comes right after it
// counts. A chord goes on to one of as many notes from the lowest up, so its shape can slide.
// A string that somebody chose stays. The other note moves there if it can.
function target({ notes, instrument, ppq }, { fingers, strings }, candidates, note) {
  const string = fingers.get(note.id).string
  const after = candidates.filter(({ tick, duration }) => duration && tick >= endOf(note) && tick <= endOf(note) + ppq)
  if (!after.length) return { string }
  const first = Math.min(...after.map(({ tick }) => tick)), beat = after.filter(({ tick }) => tick === first).sort(byPitch)
  const struck = notes.filter(({ tick, duration }) => duration && tick === note.tick).sort(byPitch)
  const next = beat.find(({ id }) => strings.get(id) === string) ??
    (beat.length === 1 ? beat[0] : struck.length === beat.length ? beat[struck.indexOf(note)] : beat.find(({ id }) => fingers.get(id)?.string === string))
  if (!next) return { string, isElsewhere: true }
  const chosen = new Set([note, next].flatMap(({ id }) => strings.has(id) ? [strings.get(id)] : []))
  // Notes without a chosen string make room.
  const isFree = at => notes.every(other => other === note || other === next || strings.get(other.id) !== at ||
    endOf(other) <= note.tick || other.tick >= endOf(next))
  const choices = chosen.size ? [...chosen] : [string, ...instrument.tuning.keys().map(index => index + 1)]
  const shared = chosen.size < 2 && choices.find(at => playable(instrument, at, note.pitch) && playable(instrument, at, next.pitch) && isFree(at))
  return shared ? { string: shared, next } : { string, isElsewhere: true }
}

// The same request once more takes the joins off. Between several picked beats only the
// steps from one to the next are joined, over what is not picked. A single beat leads to
// whatever comes next.
export function joining({ joins, ...state }, chosen, kind) {
  const ids = new Set(chosen.map(note => note.id))
  // Each step stays on the string that the one before it came to.
  const placed = { fingers: new Map(state.fingers), strings: new Map(state.strings) }
  const found = []
  for (const note of chosen.filter(({ id, duration }) => duration && state.fingers.has(id)).sort((a, b) => a.tick - b.tick || byPitch(a, b))) {
    const candidates = chosen.some(({ tick }) => tick >= endOf(note)) ? chosen : state.notes
    const step = { note, ...target(state, placed, candidates, note) }
    found.push(step)
    if (step.next && (chosen.length === 1 || ids.has(step.next.id))) for (const { id } of [note, step.next]) {
      placed.fingers.set(id, { string: step.string })
      placed.strings.set(id, step.string)
    }
  }
  const inside = found.filter(({ next }) => next && ids.has(next.id)), asked = inside.length ? inside : found
  const fit = asked.filter(({ note, next, isElsewhere }) => !isElsewhere && next?.pitch !== note.pitch)
  if (!fit.length) return { problem: asked.some(({ isElsewhere }) => isElsewhere) ? 'elsewhere' : asked.length ? 'same' : 'unplaced' }
  const isOn = fit.every(({ note }) => joins.get(note.id) === kind)
  return {
    choices: fit.map(({ note }) => [note.id, isOn ? undefined : kind]),
    positions: isOn ? [] : fit.flatMap(({ note, string, next }) => [note, ...next ? [next] : []].map(({ id }) => ({ id, string }))),
  }
}
