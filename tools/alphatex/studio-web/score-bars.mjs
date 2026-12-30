import { barAt, barSpan, meterSegments } from '../meter-bars.mjs'
import { applySourceEdits, describePerformance } from '../studio-performance.mjs'
import { sourceEditsFor } from './score-draft.mjs'
import { checkedClock, clockForEdit, scoreTick } from '../studio-clock.mjs'
import { checkedSections, emptySheet, keepStaves } from '../studio-sheet.mjs'
import { selectionBar } from './proposal-audition.mjs'
import { scoreBarIndex } from './score-bar-index.mjs'
import { joined, keyOfGap } from './section-keys.mjs'
import { writtenUntil } from './note-index.mjs'

// Index rests and repeated occurrences without allocating a row per bar.
export function scorePages(song, horizon, perPage) {
  if (!Number.isSafeInteger(perPage) || perPage < 1) return null
  const timeline = scoreBarIndex(song, horizon)
  if (!timeline) return null
  const { count, incomplete, byIndex } = timeline
  function indexAt(tick) {
    const location = timeline.byTick(tick)
    return location ? Math.floor(location.index / perPage) : null
  }
  function bars(index) {
    const result = [], start = index * perPage
    for (let i = start; i < Math.min(start + perPage, count); i++) {
      const bar = byIndex(i)
      if (incomplete) {
        // Check across page boundaries too. A hidden interval cannot be
        // part of a tie between two adjacent systems on the screen.
        if (bar.startTick !== (i ? byIndex(i - 1).endTick : 0)) bar.breakBefore = true
        if (bar.endTick < (i + 1 < count ? byIndex(i + 1).startTick : horizon)) bar.breakAfter = true
      }
      result.push(bar)
    }
    return result
  }
  // Only complete pages strictly inside one run have repeating geometry.
  const length = Math.ceil(count / perPage)
  const cuts = new Set([0, length - 1, length])
  for (const first of timeline.starts) {
    // A fresh accidental on the far side of a gap can change the width
    // of the first system even when the same note is held for many pages.
    if (incomplete && first % perPage === 0) cuts.add(first / perPage + 1)
    if (!first) continue
    const page = Math.floor((first - 1) / perPage)
    cuts.add(page)
    cuts.add(page + 1)
  }
  return { length, cuts, incomplete, indexAt, bars }
}

export function pageOf(song, at, horizon, count) {
  const pages = scorePages(song, horizon, count)
  if (!pages) return []
  const index = pages.indexAt(at)
  return index === null ? [] : pages.bars(index)
}

// A save can be undone too. Use the timing of the current draft even if
// the saved file has since acquired a different meter and silent tail.
export function scoreSong(song, draft) {
  const sheet = draft.sheet
  if (song.sheet === sheet) return song
  if (song.sheet?.clock === sheet?.clock && song.sheet?.endTick === sheet?.endTick) return { ...song, sheet }
  if (sheet?.clock) return { ...song, sheet, ticks: sheet.endTick, meters: sheet.clock.meters, tempos: sheet.clock.tempos }
  if (song.sheet?.clock || song.sheet?.endTick) {
    // A saved insertion may have pushed the last note past the file's
    // original end marker. Undo the notes before measuring the restored song.
    const source = applySourceEdits(song.kind, song.midi, sourceEditsFor(song, draft))
    const { ticks, meters, tempos } = describePerformance({ kind: song.kind, sheet }, source)
    return { ...song, sheet, ticks, meters, tempos }
  }
  return { ...song, sheet, ticks: Math.max(song.ticks, sheet?.endTick ?? 0) }
}

export function writtenEnd(song, draft) {
  let end = song.ticks ?? 0
  for (const track of [...draft.tracks, ...draft.parts]) end = Math.max(end, writtenUntil(track.notes))
  const bar = selectionBar(song, Math.max(0, end - 1), Math.max(end, 1))
  return bar?.endTick ?? Math.max(end, 1)
}

const ordered = rows => rows.sort((a, b) => a.tick - b.tick)
const at = (rows, tick) => rows.findLast(row => row.tick <= tick)
const lengthOf = ({ numerator, denominator }, ppq) => scoreTick(ppq * 4 * numerator / denominator)

// One splice in the shared time line.
function splice(song, range, edit) {
  const { startTick: start, endTick: end } = range
  const meters = meterSegments(song.meters), { ppq } = song
  const through = tick => barSpan(tick, meters, ppq)
  if (start !== through(start).start || end !== through(end - 1).end)
    throw new Error('마디 경계에서 구간을 다시 고르세요.')
  switch (edit.kind) {
    case 'insert': {
      if (!Number.isSafeInteger(edit.count) || edit.count < 1) throw new Error('넣을 마디 수를 입력하세요.')
      const cut = edit.after ? end : start
      const inherit = edit.after ? end - 1 : start
      const length = scoreTick(lengthOf(at(meters, inherit), ppq) * edit.count)
      return { cut, until: cut, length, inherit, move: tick => tick < cut ? tick : tick + length }
    }
    case 'duplicate':
      return { cut: end, until: end, length: end - start, copy: start, move: tick => tick < end ? tick : tick + end - start }
    case 'delete':
      return { cut: start, until: end, length: 0, move: tick => tick < start ? tick : Math.max(start, tick - (end - start)) }
    case 'tempo':
      return { cut: start, until: end, length: end - start }
    case 'meter': {
      // Notes keep their place and length, and the bar lines are drawn anew.
      const { numerator, denominator } = edit
      const ticks = lengthOf(edit, ppq)
      if (!ticks) throw new Error('마디 길이는 0보다 커야 합니다.')
      const barsFrom = tick => barAt(end - 1, meters, ppq).bar - barAt(tick, meters, ppq).bar + 1
      // The bars left empty at the end of the selection stay as many as they were.
      const used = edit.used <= start ? 0 : Math.min(edit.used, end) - start
      const empty = used ? barsFrom(start + used - 1) - 1 : barsFrom(start)
      const length = scoreTick(ticks * (Math.ceil(used / ticks) + empty))
      return { cut: start, until: end, length, meter: { numerator, denominator },
        move: tick => tick < start ? tick : tick >= end ? tick - end + start + length : Math.min(tick, start + length) }
    }
    default: throw new Error('알 수 없는 마디 편집입니다.')
  }
}

// Preserve the value in effect beyond a selection, even when the only
// change setting it was inside a deleted bar.
function conductor(rows, field, change, edit, horizon) {
  const { cut, until, length, copy, meter, move } = change
  const tail = cut + length
  if (edit.kind === 'tempo' && field === 'meters') return rows
  const result = rows.filter(row => row.tick < cut)
  const put = (tick, row) => result.push({ ...row, tick })
  if (length) {
    if (edit.kind === 'tempo') put(cut, { bpm: edit.bpm })
    else if (copy !== undefined) {
      put(cut, at(rows, copy))
      for (const row of rows) if (row.tick > copy && row.tick < cut) put(cut + row.tick - copy, row)
    } else if (edit.kind === 'insert') {
      // Take both tempo and the full MIDI meter from the selected side.
      // Meter segments used for bar arithmetic omit the metronome bytes.
      put(cut, at(rows, change.inherit))
    } else if (field === 'meters') put(cut, meter)
    else {
      put(cut, at(rows, cut))
      for (const row of rows) if (row.tick > cut && row.tick < until && move(row.tick) < tail) put(move(row.tick), row)
    }
  }
  if (until < horizon || !result.length) put(tail, at(rows, until))
  for (const row of rows) if (row.tick > until) put(row.tick - until + tail, row)
  return [...new Map(result.map(row => [row.tick, row])).values()]
}

// Insertions leave a genuine rest in every voice. A note held across
// the cut has a second attack on the far side, with its original release.
function pieces(start, end, { cut, until, length, copy, move }, kind) {
  if (!move) return [[start, end]]
  // Immediate releases belong to the bar of their attack. The far end
  // of a selection is already the first tick of the following bar.
  if (kind === 'delete') return start >= cut && start < until && end <= until ? [] : [[move(start), move(end)]]
  const result = []
  if (start < cut) result.push([start, Math.min(end, cut)])
  if (copy !== undefined && start < cut && (end > copy || start === copy))
    result.push([Math.max(start, copy) + length, Math.min(end, cut) + length])
  if (end > cut || start >= cut) result.push([Math.max(start, cut) + length, end + length])
  return result
}

function movedTrack(track, source, change, kind, clone, cutShort) {
  if (!change.move) return track
  const notes = track.notes.flatMap(note => {
    const spans = kind === 'meter' ? [[change.move(note.tick), change.move(note.tick) + note.duration]]
      : pieces(note.tick, note.tick + note.duration, change, kind)
    return spans.map(([tick, end], index) => {
      const duration = scoreTick(end) - scoreTick(tick)
      if (!index && tick === note.tick && duration === note.duration) return note
      const id = index ? clone(track.id, note.id, source) : note.id
      // Its last piece goes on to the next note. The others end where the bars were cut.
      if (index < spans.length - 1 && note.tick + note.duration > change.cut) cutShort.add(id)
      return { ...note, id, tick, duration }
    })
  })
  return { ...track, notes: ordered(notes) }
}

// Where the last note that sounds in a range ends, or the start of the range. A
// section and a tempo that begin over a rest keep the bar that they begin in.
function usedUntil({ tracks, parts }, { sections, tempos }, { startTick, endTick }) {
  let until = startTick
  for (const { notes } of [...tracks, ...parts]) for (const { tick, duration } of notes)
    if (tick < endTick && tick + Math.max(1, duration) > startTick) until = Math.max(until, tick + Math.max(1, duration))
  for (const tick of [...sections.map(row => row.startTick), ...tempos.map(row => row.tick)])
    if (tick >= startTick && tick < endTick) until = Math.max(until, tick + 1)
  return until
}

export function editBars(song, draft, range, edit, newId = () => crypto.randomUUID()) {
  if (!['phrase', 'midi', 'dawproject'].includes(song.kind) || song.id.startsWith('native-'))
    throw new Error('편집용 MIDI 사본에서 마디를 바꾸세요.')
  const sheet = draft.sheet ?? emptySheet, horizon = writtenEnd(song, draft)
  const change = splice(song, range, edit.kind !== 'meter' ? edit
    : { ...edit, used: usedUntil(draft, { sections: sheet.sections, tempos: sheet.clock?.tempos ?? song.tempos }, range) })
  const { cut, until, length, move } = change
  const clock = clockForEdit(song, sheet, move)
  const timing = checkedClock({ ...clock,
    tempos: conductor(clock.tempos, 'tempos', change, edit, horizon),
    meters: conductor(clock.meters, 'meters', change, edit, horizon),
  }, song.ppq)
  const endTick = scoreTick(Math.max(until, horizon) - until + cut + length)
  const copies = new Map(), cutShort = new Set()
  function clone(track, before, source) {
    const id = (source ? 'new:' : '') + newId()
    if (!copies.has(track)) copies.set(track, new Map())
    const byNote = copies.get(track)
    if (!byNote.has(before)) byNote.set(before, [])
    byNote.get(before).push(id)
    return id
  }
  const tracks = draft.tracks.map(track => movedTrack(track, true, change, edit.kind, clone, cutShort))
  const parts = draft.parts.map(track => movedTrack(track, false, change, edit.kind, clone, cutShort))
  const staves = sheet.staves.map(staff => ({ ...staff, positions: staff.positions.flatMap(position => [
    position, ...(copies.get(staff.id)?.get(position.id) ?? []).map(id => ({ ...position, id })),
  ].map(({ join, ...place }) => join && !cutShort.has(place.id) ? { ...place, join } : place)) }))
  const spansOf = row => edit.kind === 'meter' ? [[move(row.startTick), move(row.endTick)]]
    : pieces(row.startTick, row.endTick, change, edit.kind)
  const kept = sheet.sections.flatMap(row => spansOf(row).map(([startTick, endTick]) => ({ ...row, startTick, endTick })))
  const gap = edit.kind === 'insert' ? keyOfGap(sheet.sections, change.inherit, cut, cut + length) : []
  const sections = joined([...kept, ...gap].sort((a, b) => a.startTick - b.startTick))
  const next = { endTick, sections: checkedSections(sections), staves, clock: timing }
  const result = { ...draft, tracks, parts, sheet: keepStaves(next, [...tracks, ...parts], 'edit') }
  return { draft: result, start: cut, end: cut + length }
}
