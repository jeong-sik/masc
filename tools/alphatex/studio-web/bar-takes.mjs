// The same bars in up to three versions, to hear them one after the other in one place.
// One version is in the song at a time, and what is edited there belongs to it. Each of
// the others is the state that the song was in when it was left, as a step to undo is.
import { emptySheet, instrumentFor, joinsFor, playable, sameScoreValue, stringsFor, withSection } from '../studio-sheet.mjs'
import { fields, fingering, keptNotation, notesIn, rewritten, withJoins } from './score-draft.mjs'
import { joined } from './section-keys.mjs'
import { isSameState } from './song-merge.mjs'
import { noteById, noteCandidates, notesFor } from './note-index.mjs'

export const takeNames = ['A', 'B', 'C']
export const takeKeys = takeNames.map(name => name.toLowerCase())
const lanes = ({ tracks, parts }) => [...tracks, ...parts]
const sameNote = (a, b) => a === b || fields.every(name => a[name] === b[name])

// The notes that a track has in these bars in either state. A note that was moved over
// the edge of them goes with its version from both sides.
function laneOf(track, other, range, fragments) {
  const ids = new Set([...notesIn(track, range), ...other ? notesIn(other, range) : []].map(note => note.id))
  for (const id of fragments?.get(track.id) ?? []) ids.add(id)
  const among = lane => lane?.notes.filter(note => ids.has(note.id)) ?? []
  return { now: among(track), then: among(other) }
}

const sectionsIn = (sheet, { startTick, endTick }) => joined((sheet ?? emptySheet).sections.flatMap(row => {
  const from = Math.max(row.startTick, startTick), until = Math.min(row.endTick, endTick)
  return from < until ? [{ ...row, startTick: from, endTick: until }] : []
}))

// The song of `draft` with the notes, strings, keys and chords of these bars as they are
// in `state`. It is the same object where that changes nothing.
export function withBarsOf(draft, state, range, fragments) {
  const there = new Map(lanes(state).map(track => [track.id, track])), edits = new Map(), strung = []
  for (const track of lanes(draft)) {
    const other = there.get(track.id)
    if (other === track && draft.sheet === state.sheet) continue
    const { now, then } = laneOf(track, other, range, fragments), left = new Map(then.map(note => [note.id, note]))
    const changes = now.flatMap(note => {
      const kept = left.get(note.id)
      left.delete(note.id)
      return kept && sameNote(note, kept) ? [] : [[note, kept]]
    })
    for (const note of left.values()) changes.push([undefined, note])
    if (changes.length) edits.set(track, changes)
    if (then.length) strung.push({ id: track.id, notes: then, strings: stringsFor(state.sheet ?? emptySheet, other),
      joins: joinsFor(state.sheet ?? emptySheet, other) })
  }
  let next = edits.size ? keptNotation(rewritten(draft, edits)) : draft
  for (const { id, notes, strings, joins } of strung) {
    const track = lanes(next).find(item => item.id === id), instrument = instrumentFor(next.sheet ?? emptySheet, track)
    const now = stringsFor(next.sheet ?? emptySheet, track)
    const positions = notes.filter(note => strings.get(note.id) !== now.get(note.id) && playable(instrument, strings.get(note.id), note.pitch))
      .map(note => ({ id: note.id, string: strings.get(note.id) }))
    if (positions.length) next = fingering(next, track, positions)
    const before = joinsFor(next.sheet ?? emptySheet, track)
    const choices = notes.filter(note => joins.get(note.id) !== before.get(note.id)).map(note => [note.id, joins.get(note.id)])
    if (choices.length) next = withJoins(next, track, choices)
  }
  const sections = sectionsIn(state.sheet, range)
  if (sameScoreValue(sectionsIn(next.sheet, range), sections)) return next
  const sheet = sections.reduce((all, row) => withSection(all, row, row), withSection(next.sheet ?? emptySheet, range, null))
  return { ...next, sheet: { ...sheet, sections: joined(sheet.sections) } }
}

// Whether these bars hold the same notes, strings, keys and chords in both states.
const written = (state, range, fragments) => ({ sections: sectionsIn(state.sheet, range), notes: Object.fromEntries(lanes(state).flatMap(track => {
  const strings = stringsFor(state.sheet ?? emptySheet, track), joins = joinsFor(state.sheet ?? emptySheet, track)
  const notes = notesIn(track, range), ids = fragments?.get(track.id)
  if (ids) notes.push(...notesFor(track.notes, ids))
  return notes.map(note => [track.id + ' ' + note.id, [...fields.map(name => note[name]), strings.get(note.id), joins.get(note.id)]])
})) })
export const isSameIn = (range, a, b, fragments) => sameScoreValue(written(a, range, fragments), written(b, range, fragments))

// Lazy undo steps may outlive the comparison. Keep only the IDs with them.
const renameFragments = fragments => byTrack => {
  for (const [track, ids] of fragments) {
    for (const [id, next] of byTrack.get(track) ?? []) if (ids.has(id)) ids.add(next)
  }
}

// `past` and `future` are how many steps lead away from here. Beyond them the song was
// not compared yet, and could have had other bars. `loop` is what was repeated before.
export function barTakes(range, draft, { past, future, loop }) {
  const left = new Map([[takeNames[0], draft]])
  // Which version was on at each step to undo. Two versions can be the same state.
  const on = new WeakMap()
  let active = takeNames[0]
  // A replacement can cut a sustained note in two, leaving both attacks
  // outside the selection. Only those fragments travel with the take.
  const fragments = new Map()
  const isIn = (name, state) => withBarsOf(state, left.get(name), range, fragments) === state
  // Edits within a take and changes to its cut notes do not add a shared
  // attack. Only check other versions when a shared key or time changes.
  function changesSharedNotes(track, before) {
    if (track.notes === before?.notes) return false
    const linked = fragments.get(track.id)
    return track.notes.some((note, index) => {
      if (note === before?.notes[index] || linked?.has(note.id) ||
        note.tick >= range.startTick && note.tick < range.endTick) return false
      const was = before && noteById(before.notes, note.id)
      return !was || was.pitch !== note.pitch || was.tick !== note.tick || was.duration !== note.duration
    })
  }
  return {
    range, loop,
    same: (a, b) => isSameIn(range, a, b, fragments),
    include(parts) {
      for (const [track, id] of parts) {
        if (!fragments.has(track)) fragments.set(track, new Set())
        fragments.get(track).add(id)
      }
    },
    renamed: renameFragments(fragments),
    // Use the switch itself to validate new notes, moves, resizes, chords
    // and pasted notes alike. No history or active take is changed here.
    checkShared(before, next) {
      if (left.size < 2) return
      const prior = new Map(lanes(before).map(track => [track.id, track]))
      if (!lanes(next).some(track => changesSharedNotes(track, prior.get(track.id)))) return
      for (const [name, version] of left) {
        if (name === active) continue
        try { withBarsOf(next, version, range, fragments) }
        catch (error) { throw new Error(name + '안과 함께 쓸 수 없습니다. ' + error.message, { cause: error }) }
      }
    },
    // Whole bars also erase what used to sound there, including the
    // silent part of a pasted bar. Protect the other side of a cut.
    checkPlacement(start, end, replacements = []) {
      if (start >= range.startTick && end <= range.endTick) return
      if (start < range.endTick && end > range.startTick)
        throw new Error('비교 구간의 경계를 넘습니다. 구간 안에 맞추거나 비교를 끝내고 다시 시도하세요.')
      for (const { t } of replacements) {
        const linked = fragments.get(t.id)
        for (const [name, version] of left) {
          const track = name === active ? t : lanes(version).find(other => other.id === t.id)
          if (!track) continue
          for (const note of noteCandidates(track.notes, start, end)) {
            const until = note.tick + note.duration
            if (note.tick >= end || until <= start) continue
            if (!linked?.has(note.id) && (note.tick >= range.endTick || until <= range.startTick)) continue
            throw new Error(t.name + ' 트랙에서 비교하는 마디와 이어진 음이 있습니다. 비교를 끝내거나 이어진 마디를 함께 비교하세요.')
          }
        }
      }
    },
    active: () => active,
    has: name => left.has(name),
    free: () => takeNames.find(name => !left.has(name)),
    size: () => left.size,
    // The song with this version. One that is not there yet begins as a copy. The state
    // that was left is used again if it is the same, as it can be the one that is saved.
    from(name, state) {
      if (name === active || !left.has(name)) return state
      const next = withBarsOf(state, left.get(name), range, fragments)
      return next !== state && isSameState(left.get(name), next) ? left.get(name) : next
    },
    holds: state => [...left.values()].includes(state),
    choose(name, state, next) {
      left.set(active, state)
      left.set(name, next)
      active = name
    },
    edited() { future = 0 },
    leaves: (steps, back) => steps <= (back ? past : future),
    marks(step) {
      on.set(step, active)
      return step
    },
    stepped(step, state) {
      active = on.get(step) ?? [active, ...takeNames].find(name => left.has(name) && isIn(name, state)) ?? active
    },
    states: () => [...left.values()],
    // A save makes other states and steps of all of them, in the same order.
    saved(states, state, before, after) {
      for (const [i, name] of [...left.keys()].entries()) left.set(name, name === active ? state : states[i])
      for (const [i, step] of before.entries()) if (on.has(step)) on.set(after[i], on.get(step))
    },
  }
}
