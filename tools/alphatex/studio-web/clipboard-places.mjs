import { noteById } from './note-index.mjs'
import { selectionSpan } from './proposal-audition.mjs'

// The two addresses belong to this open score. The clipboard itself can
// still travel to a different song. Returning never reapplies its contents.
function at(place, id, range, picked) {
  if (!place || id !== place.track || picked.length !== place.ids.length) return false
  if (picked.length) return picked.every((note, i) => note === place.ids[i])
  return range?.startTick === place.bars.startTick && range?.endTick === place.bars.endTick
}

export function clipboardPlaces() {
  let source, back
  return {
    clear() { source = back = undefined },
    copy(place) {
      if (!place) { source = back = undefined; return }
      if (!at(source, place.track, place.bars, place.ids)) back = source
      source = place
    },
    next(id, range, picked) {
      return at(source, id, range, picked) ? back : source
    },
    remember(place) {
      if (source && place && !at(source, place.track, place.bars, place.ids)) back = place
    },
  }
}

// Resolve the stored IDs against the live track before changing focus.
// A removed fret must never turn into a whole measure ready to cut.
export function resolvePlace(place, track, timing, horizon) {
  if (!track) return null
  const { bars, ids } = place
  let start = bars.startTick, last = bars.endTick - 1, note
  if (ids.length) {
    start = Infinity
    last = 0
    for (const id of ids) {
      note = noteById(track.notes, id)
      if (!note) return null
      start = Math.min(start, note.tick)
      last = Math.max(last, note.tick + Math.max(1, note.duration) - 1)
    }
  }
  const range = selectionSpan(timing, start, last, horizon)
  if (!range || !ids.length && (start !== range.startTick || last + 1 !== range.endTick)) return null
  return { range, note }
}
