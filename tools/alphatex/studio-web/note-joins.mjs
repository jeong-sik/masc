// Which notes take a slide or a hammer when a musician asks for one, and the strings
// that they need for it.
import { linksOf } from '../studio-joins.mjs'
import { playable } from '../studio-sheet.mjs'
import { fingersFor } from './score-fingering.mjs'

const endOf = note => note.tick + note.duration

const byPitch = (a, b) => a.pitch - b.pitch

// Whether these steps are the ones that are drawn and heard with these strings. A note
// between two picked ones can still end up on their string.
function leads({ notes, instrument, ppq }, strings, steps, kind) {
  const links = linksOf(notes, fingersFor(notes, instrument, strings), new Map(steps.map(({ note }) => [note.id, kind])), ppq)
  return steps.every(({ note, next }) => links.get(note.id)?.note === next)
}

// The note that `note` can lead to, with the string for both. Only what comes right after it
// counts. A chord goes on to one of as many notes from the lowest up, so its shape can slide.
// A string that somebody chose stays. The other note moves there if it can.
function target({ notes, instrument, ppq }, { fingers, strings, steps }, candidates, note, kind) {
  const string = fingers.get(note.id).string
  const after = candidates.filter(({ tick, duration }) => duration && tick >= endOf(note) && tick <= endOf(note) + ppq)
  if (!after.length) return { string }
  const first = Math.min(...after.map(({ tick }) => tick)), beat = after.filter(({ tick }) => tick === first).sort(byPitch)
  const struck = notes.filter(({ tick, duration }) => duration && tick === note.tick).sort(byPitch)
  const next = beat.find(({ id }) => strings.get(id) === string) ??
    (beat.length === 1 ? beat[0] : struck.length === beat.length ? beat[struck.indexOf(note)] : beat.find(({ id }) => fingers.get(id)?.string === string))
  if (!next) return { string, problem: 'elsewhere' }
  const chosen = new Set([note, next].flatMap(({ id }) => strings.has(id) ? [strings.get(id)] : []))
  // Notes without a chosen string make room.
  const isFree = at => notes.every(other => other === note || other === next || strings.get(other.id) !== at ||
    endOf(other) <= note.tick || other.tick >= endOf(next))
  const between = notes.filter(({ tick, duration }) => duration && tick >= endOf(note) && tick < next.tick)
  const isReached = at => between.every(({ id }) => strings.has(id)) || next.pitch === note.pitch ||
    leads({ notes, instrument, ppq }, new Map([...strings, [note.id, at], [next.id, at]]), [...steps, { note, next }], kind)
  const choices = chosen.size ? [...chosen] : [string, ...instrument.tuning.keys().map(index => index + 1)]
  const shared = chosen.size < 2 && choices.find(at => playable(instrument, at, note.pitch) && playable(instrument, at, next.pitch) &&
    isFree(at) && isReached(at))
  return shared ? { string: shared, next } : { string, problem: chosen.size < 2 && between.length ? 'between' : 'elsewhere' }
}

// The same request once more takes the joins off. Between several picked beats only the
// steps from one to the next are joined, over what is not picked. A single beat leads to
// whatever comes next.
export function joining({ joins, ...state }, chosen, kind) {
  const isBeforePicked = note => chosen.some(({ tick }) => tick >= endOf(note))
  const isPhrase = chosen.some(isBeforePicked), candidates = isPhrase ? chosen : state.notes
  // Each step stays on the string that the one before it came to.
  const placed = { fingers: new Map(state.fingers), strings: new Map(state.strings), steps: [] }
  const found = []
  for (const note of chosen.filter(note => note.duration && state.fingers.has(note.id) && (!isPhrase || isBeforePicked(note)))
    .sort((a, b) => a.tick - b.tick || byPitch(a, b))) {
    const step = { note, ...target(state, placed, candidates, note, kind) }
    found.push(step)
    if (!step.next || step.next.pitch === note.pitch) continue
    placed.steps.push(step)
    for (const { id } of [note, step.next]) {
      placed.fingers.set(id, { string: step.string })
      placed.strings.set(id, step.string)
    }
  }
  const led = found.filter(({ next, problem }) => next || problem), asked = led.length ? led : found
  const fit = asked.filter(({ note, next, problem }) => !problem && next?.pitch !== note.pitch)
  if (!fit.length) return { problem: asked.find(({ problem }) => problem)?.problem ?? (asked.length ? 'same' : 'unplaced') }
  if (fit.every(({ note }) => joins.get(note.id) === kind)) return { choices: fit.map(({ note }) => [note.id, undefined]), positions: [] }
  const positions = fit.flatMap(({ note, string, next }) => [note, ...next ? [next] : []].map(({ id }) => ({ id, string })))
  const strings = new Map([...state.strings, ...positions.map(({ id, string }) => [id, string])])
  return leads(state, strings, fit, kind) ? { choices: fit.map(({ note }) => [note.id, kind]), positions } : { problem: 'between' }
}
