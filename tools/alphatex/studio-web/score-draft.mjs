import { applySourceEdits, trackSounds, validatePartRoutes } from '../studio-performance.mjs'
import { scoredPerformance } from '../studio-clock.mjs'
import { dynamicChanges } from '../studio-dynamics.mjs'
import { emptySheet, instrumentFor, joinsFor, keepStaves, playable, stringsFor, withSection, withStaff } from '../studio-sheet.mjs'
import { drumChannel, movedHarmony, movedTonic } from './harmony.mjs'
import { withKey } from './section-keys.mjs'
import { editOverlaps } from './note-edits.mjs'
import { noteCandidates } from './note-index.mjs'

export const fields = ['tick', 'duration', 'pitch', 'velocity']
function noteValues(note) {
  return Object.fromEntries(fields.map((k) => [k, note[k]]))
}
function editList(original, edited, source) {
  const removed = [], result = []
  const deleted = new Set(source?.changes.filter(event => event.removed).map(event => event.id))
  const [saved, here] = [original, edited].map((tracks) => new Map(tracks.map((t) => [t.id, t])))
  for (const id of new Set([...saved.keys(), ...here.keys()])) {
    const before = saved.get(id), after = here.get(id), track = after ?? before
    if (before === after) continue
    const old = new Map(before?.notes.map((n) => [n.id, n]))
    for (const n of after?.notes ?? []) {
      const prev = old.get(n.id)
      if (prev) {
        old.delete(n.id)
        if (fields.some((f) => n[f] !== prev[f])) result.push({ kind: 'change', id: n.id, ...noteValues(n) })
      } else if (deleted.has(n.id)) {
        result.push({ kind: 'restore', id: n.id, off: n.off, ...noteValues(n) })
      } else
        result.push({
          kind: 'insert',
          id: n.id,
          track: track.index,
          channel: n.channel ?? track.channel,
          ...(n.release && { release: n.release }),
          ...noteValues(n),
        })
    }
    for (const id of old.keys()) removed.push({ kind: 'remove', id })
  }
  return removed.concat(result)
}

export function sourceEditsFor(song, draft) {
  if (!['midi', 'dawproject'].includes(song.kind)) return []
  // A tie must observe its two attacks as they stood at that edit,
  // including the notes inserted in this draft.
  const checkpoint = draft.sourceTie
  const changes = editList(checkpoint?.tracks ?? song.tracks, draft.tracks, song.midi)
  return checkpoint ? checkpoint.edits.concat(changes) : changes
}

export function scoreBody(song, draft) {
  return { id: song.id, revision: song.revision, parts: draft.parts, edits: sourceEditsFor(song, draft),
    sounds: trackSounds(draft.tracks), ...(song.sheet || draft.sheet ? { sheet: draft.sheet ?? null } : {}) }
}

// A structural edit touches every track. Check it against the actual
// note-on/off pairs before replacing any part of the current revision.
export function checkedDraft(song, draft) {
  const source = applySourceEdits(song.kind, song.midi, sourceEditsFor(song, draft))
  if (draft.sheet?.clock) scoredPerformance(source, draft.sheet)
  validatePartRoutes(draft.parts, draft.tracks)
  return draft
}

export function fingering(draft, track, positions) {
  const sheet = draft.sheet ?? emptySheet, strings = stringsFor(sheet, track), joins = joinsFor(sheet, track)
  for (const { id, string, join } of positions) {
    strings.set(id, string)
    if (join) joins.set(id, join)
  }
  return { ...draft, sheet: withStaff(sheet, track, instrumentFor(sheet, track), strings, joins) }
}

// Each note named here goes on to the next one of its string so, or is let go of. It has a string by now.
export function withJoins(draft, track, choices) {
  const { sheet } = draft, joins = joinsFor(sheet, track)
  for (const [id, join] of choices) {
    if (join) joins.set(id, join)
    else joins.delete(id)
  }
  return { ...draft, sheet: withStaff(sheet, track, instrumentFor(sheet, track), stringsFor(sheet, track), joins) }
}

export function retuned(draft, track, instrument) {
  const sheet = draft.sheet ?? emptySheet, strings = stringsFor(sheet, track)
  for (const note of track.notes) {
    if (!playable(instrument, strings.get(note.id), note.pitch)) strings.delete(note.id)
  }
  return { ...draft, sheet: withStaff(sheet, track, instrument, strings) }
}

export function keptNotation(draft) {
  const sheet = keepStaves(draft.sheet, [...draft.tracks, ...draft.parts], 'edit')
  return sheet === draft.sheet ? draft : { ...draft, sheet }
}

export const notesIn = (track, range) =>
  range ? noteCandidates(track.notes, range.startTick, range.endTick)
    .filter(n => n.tick >= range.startTick && n.tick < range.endTick) : []

export function transformed(notes, kind, amount) {
  if (!notes.length) throw new Error('이 구간에 시작하는 음표가 없습니다.')
  if (kind === 'dynamics') return dynamicChanges(notes, amount)
  const first = notes.reduce((a, b) => a.tick <= b.tick ? a : b)
  const end = notes.reduce((value, n) => Math.max(value, n.tick + n.duration), 0)
  const transpose = (n, pitch) => {
    if (!Number.isInteger(pitch) || pitch < 0 || pitch > 127) throw new Error('이동할 음이 MIDI 음역을 벗어나서 그대로 두었습니다.')
    return { ...n, pitch }
  }
  return notes.map(n => {
    switch (kind) {
      case 'transpose': return [n, transpose(n, n.pitch + amount)]
      case 'invert': return [n, transpose(n, 2 * first.pitch - n.pitch)]
      case 'reverse': return [n, { ...n, tick: first.tick + (end - n.tick - n.duration) }]
      default: throw new Error('지원하지 않는 음표 변환입니다.')
    }
  })
}

// Replaces notes of several tracks in one step. Each track is checked among the
// others as they will be, since two staves of a piano can share their keys.
export function rewritten(draft, edits) {
  const put = track => {
    const changes = edits.get(track)
    if (!changes) return track
    const after = new Map(changes.filter(([before]) => before))
    return { ...track, notes: [...track.notes.flatMap(note => after.has(note) ? after.get(note) ?? [] : note),
      ...changes.filter(([before]) => !before).map(([, note]) => note)] }
  }
  const next = { ...draft, tracks: draft.tracks.map(put), parts: draft.parts.map(put) }
  for (const [track, changes] of edits) {
    const among = (before, after) => before.map((item, i) => item === track ? item : after[i])
    if (editOverlaps({ tracks: among(draft.tracks, next.tracks), parts: among(draft.parts, next.parts) }, track, changes))
      throw new Error(track.name + ' 트랙에서 같은 높이의 음과 겹칩니다. 앞뒤 음의 길이를 확인하세요.')
  }
  return next
}

// Another key for the bars of every track with a pitch, and for the sections there.
// `keys` are those in effect. One from the file gives the bars a section in the new key.
export function inAnotherKey(draft, range, semitones, writable, keys = []) {
  const edits = new Map()
  for (const track of [...draft.tracks, ...draft.parts]) {
    if (track.channel === drumChannel || !writable(track)) continue
    const notes = notesIn(track, range)
    if (notes.length) edits.set(track, transformed(notes, 'transpose', semitones))
  }
  const within = (startTick, endTick) => ({ startTick: Math.max(startTick, range.startTick), endTick: Math.min(endTick, range.endTick) })
  let sheet = draft.sheet ?? emptySheet
  for (const section of sheet.sections) {
    const part = within(section.startTick, section.endTick)
    if (part.startTick < part.endTick) sheet = withSection(sheet, part, movedHarmony(section, semitones))
  }
  for (const [i, { tick, key, fromFile }] of keys.entries()) {
    const part = within(tick, keys[i + 1]?.tick ?? range.endTick)
    if (fromFile && key && part.startTick < part.endTick)
      sheet = withKey(sheet, part, { tonic: movedTonic(key.tonic, semitones, key.scale), scale: key.scale })
  }
  return { ...rewritten(draft, edits), sheet: sheet === emptySheet ? draft.sheet : sheet }
}
