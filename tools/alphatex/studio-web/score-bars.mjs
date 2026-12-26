import { barAt, barSpan, meterSegments } from '../meter-bars.mjs'
import { applySourceEdits, describePerformance } from '../studio-performance.mjs'
import { sourceEditsFor } from './score-draft.mjs'
import { checkedClock, clockForEdit, scoreTick } from '../studio-clock.mjs'
import { checkedSections, emptySheet, keepStaves } from '../studio-sheet.mjs'
import { selectionBar } from './proposal-audition.mjs'

// Display just a page of the score, even for very long recordings. Ranges
// are always absolute, including distinct occurrences of the same GP bar.
export function pageOf(song, at, horizon, count) {
  const current = selectionBar(song, at, horizon)
  if (!current) return []
  let start = current.startTick
  const index = song.bars?.length ? song.bars.findIndex(b => b.tick === start) : -1
  for (let i = (index < 0 ? current.bar - 1 : index) % count; i > 0 && start > 0; --i) {
    const previous = selectionBar(song, start - 1, horizon)
    if (!previous || previous.startTick >= start) break
    start = previous.startTick
  }
  const bars = []
  while (start < horizon && bars.length < count) {
    const bar = selectionBar(song, start, horizon)
    if (!bar || bar.endTick <= start) break
    bars.push(bar)
    start = bar.endTick
  }
  return bars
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
  for (const track of [...draft.tracks, ...draft.parts]) {
    // An immediate release at the file's end still needs a visible attack.
    for (const n of track.notes) end = Math.max(end, n.tick + Math.max(1, n.duration))
  }
  const bar = selectionBar(song, Math.max(0, end - 1), Math.max(end, 1))
  return bar?.endTick ?? Math.max(end, 1)
}

const ordered = rows => rows.sort((a, b) => a.tick - b.tick)
const at = (rows, tick) => rows.findLast(row => row.tick <= tick)
const lengthOf = ({ numerator, denominator }, ppq) => scoreTick(ppq * 4 * numerator / denominator)

// One splice in the shared time line. Converting a bar stretches the
// material in that bar. Rounding the two endpoints keeps adjacent notes
// adjacent, including the note ending on the next bar line.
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
      const { numerator, denominator } = edit
      const ticks = lengthOf(edit, ppq)
      if (!ticks) throw new Error('마디 길이는 0보다 커야 합니다.')
      const first = barAt(start, meters, ppq).bar
      const count = barAt(end - 1, meters, ppq).bar - first + 1
      const length = scoreTick(ticks * count)
      return { cut: start, until: end, length, meter: { numerator, denominator }, move(tick) {
        if (tick < start) return tick
        if (tick >= end) return tick - end + start + length
        const bar = through(tick)
        return start + (barAt(tick, meters, ppq).bar - first) * ticks
          + Math.round((tick - bar.start) * ticks / (bar.end - bar.start))
      } }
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
  if (kind === 'meter') return [[move(start), move(end)]]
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

function movedTrack(track, source, change, kind, clone) {
  if (!change.move) return track
  const notes = track.notes.flatMap(note => {
    const spans = pieces(note.tick, note.tick + note.duration, change, kind)
    return spans.map(([tick, end], index) => {
      if (note.duration && tick === end) throw new Error('새 박자에서 한 틱보다 짧은 음이 생깁니다.')
      const duration = scoreTick(end) - scoreTick(tick)
      if (!index && tick === note.tick && duration === note.duration) return note
      const id = index ? clone(track.id, note.id, source) : note.id
      return { ...note, id, tick, duration }
    })
  })
  return { ...track, notes: ordered(notes) }
}

export function editBars(song, draft, range, edit, newId = () => crypto.randomUUID()) {
  if (!['phrase', 'midi', 'dawproject'].includes(song.kind) || song.id.startsWith('native-'))
    throw new Error('편집용 MIDI 사본에서 마디를 바꾸세요.')
  const sheet = draft.sheet ?? emptySheet, horizon = writtenEnd(song, draft)
  const change = splice(song, range, edit), { cut, until, length, move } = change
  const clock = clockForEdit(song, sheet, move)
  const timing = checkedClock({ ...clock,
    tempos: conductor(clock.tempos, 'tempos', change, edit, horizon),
    meters: conductor(clock.meters, 'meters', change, edit, horizon),
  }, song.ppq)
  const endTick = scoreTick(Math.max(until, horizon) - until + cut + length)
  const copies = new Map()
  function clone(track, before, source) {
    const id = (source ? 'new:' : '') + newId()
    if (!copies.has(track)) copies.set(track, new Map())
    const byNote = copies.get(track)
    if (!byNote.has(before)) byNote.set(before, [])
    byNote.get(before).push(id)
    return id
  }
  const tracks = draft.tracks.map(track => movedTrack(track, true, change, edit.kind, clone))
  const parts = draft.parts.map(track => movedTrack(track, false, change, edit.kind, clone))
  const staves = sheet.staves.map(staff => ({ ...staff, positions: staff.positions.flatMap(position => [
    position, ...(copies.get(staff.id)?.get(position.id) ?? []).map(id => ({ id, string: position.string })),
  ]) }))
  const sections = sheet.sections.flatMap(row => pieces(row.startTick, row.endTick, change, edit.kind)
    .map(([startTick, endTick]) => ({ ...row, startTick, endTick }))).sort((a, b) => a.startTick - b.startTick)
  const next = { endTick, sections: checkedSections(sections), staves, clock: timing }
  const result = { ...draft, tracks, parts, sheet: keepStaves(next, [...tracks, ...parts], 'edit') }
  return { draft: result, start: cut, end: cut + length }
}
