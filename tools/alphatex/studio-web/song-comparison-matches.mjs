import { drumChannel } from './harmony.mjs'
import { selectionSpan } from './proposal-audition.mjs'

// Each attack contributes its highest new pitch. A held note is not
// another attack. Simultaneous unisons use the one held longest.
function topLine(track, range) {
  if (track.channel === drumChannel) return []
  const tops = new Map()
  for (const note of track.notes) {
    if (note.channel === drumChannel || !note.duration) continue
    if (range && (note.tick < range.startTick || note.tick >= range.endTick)) continue
    const previous = tops.get(note.tick)
    if (!previous || note.pitch > previous.pitch || note.pitch === previous.pitch && note.duration > previous.duration)
      tops.set(note.tick, { tick: note.tick, pitch: note.pitch, duration: note.duration })
  }
  return [...tops.values()].sort((a, b) => a.tick - b.tick)
}

function atResolution(attacks, otherPpq) {
  // Cross-multiply once. Distinct tick fractions stay distinct without rounding.
  if (!Number.isSafeInteger(otherPpq) || otherPpq <= 0) throw new Error('4분음표의 틱 수를 확인할 수 없습니다.')
  const unit = BigInt(otherPpq)
  return attacks.map(({ tick, duration, pitch }, index) => ({
    tick, pitch, length: BigInt(duration) * unit,
    step: index ? pitch - attacks[index - 1].pitch : null,
    gap: index ? BigInt(tick - attacks[index - 1].tick) * unit : null,
  }))
}

// Compare consecutive groups of the same number of attacks, at any offset
// and in any key. Each directed interval, gap and duration is one observation.
function matching(source, target, from, best) {
  let intervals = 0, gaps = 0, lengths = 0
  for (const [index, note] of source.entries()) {
    const other = target[from + index]
    if (note.length === other.length) lengths++
    if (index && note.step === other.step) intervals++
    if (index && note.gap === other.gap) gaps++
    // The remaining attacks cannot improve on the earlier passage.
    const remaining = source.length - index - 1
    if (intervals + gaps + lengths + remaining * 3 <= best) return null
  }
  return { intervals, gaps, lengths, total: intervals + gaps + lengths }
}

const frameMs = 1000 / 60
const yieldToEditor = () => new Promise(resolve => setTimeout(resolve, 0))

function checkReference(song, reference) {
  if (song.id === reference.id) throw new Error('지금 편집 중인 곡과 다른 곡을 골라 주세요.')
  if (reference.kind === 'audio') throw new Error('비교하려면 음표가 있는 곡을 골라 주세요.')
}

export async function comparePassage({ song, track, range }, reference, signal) {
  signal?.throwIfAborted()
  checkReference(song, reference)
  return bestMatch(song, topLine(track, range), reference, signal)
}

async function bestMatch(song, attacks, reference, signal) {
  const source = atResolution(attacks, reference.ppq)
  const count = source.length
  if (count < 2) return { kind: 'short-selection' }
  const possible = count + 2 * (count - 1)
  let best = null, matchedTrack, resume = performance.now() + frameMs
  const parts = [...reference.tracks, ...reference.parts]
  for (const part of parts) {
    const line = atResolution(topLine(part), song.ppq)
    for (let from = 0; from <= line.length - count; from++) {
      if (performance.now() >= resume) {
        await yieldToEditor()
        signal?.throwIfAborted()
        resume = performance.now() + frameMs
      }
      const hits = matching(source, line, from, best?.hits.total ?? -1)
      if (!hits) continue
      const first = line[from], last = line[from + count - 1]
      matchedTrack = part
      const sameIntervals = hits.intervals === count - 1
      best = { kind: 'match', track: part.name, trackId: part.id, firstTick: first.tick, lastTick: last.tick,
        count, hits, transposition: sameIntervals ? first.pitch - source[0].pitch : null,
        nextInterval: sameIntervals ? line[from + count]?.step : undefined }
      if (hits.total === possible) break
    }
    if (best?.hits.total === possible) break
  }
  if (!best) return { kind: 'short-reference', count }
  if (!best.trackId || parts.filter(part => part.id === best.trackId).length !== 1)
    throw new Error('비교 구간을 재생할 트랙을 구분할 수 없습니다.')
  // Compare the top line, but let every voice struck in the passage ring
  // out. A bass note can easily outlast the final melody attack.
  let endTick = best.lastTick + 1
  for (const note of matchedTrack.notes) {
    if (note.duration && note.tick >= best.firstTick && note.tick <= best.lastTick)
      endTick = Math.max(endTick, note.tick + note.duration)
  }
  const bars = selectionSpan(reference, best.firstTick, endTick - 1, endTick)
  return { ...best, bars, endTick }
}

// Read only the requested projects, in the order in which they were picked.
// Keep each playback source with its own result. The idea panel receives only
// the current last pitch and one directed continuation per matching work.
export async function compareReferences({ song, track, range }, choices, { open, signal, progress }) {
  signal.throwIfAborted()
  const attacks = topLine(track, range)
  if (attacks.length < 2) return { kind: 'short-selection' }
  const rows = [], intervals = []
  for (const [index, choice] of choices.entries()) {
    signal.throwIfAborted()
    progress(index, choice)
    try {
      checkReference(song, choice)
      const reference = await open(choice.id, signal)
      signal.throwIfAborted()
      // Library entries for native documents disclose only the file name.
      // Their musical type (MIDI or phrase) is known after opening.
      if (reference.id !== choice.id)
        throw new Error('고른 곡과 다른 곡이 열렸어요. 목록을 다시 불러오세요.')
      checkReference(song, reference)
      const passage = await bestMatch(song, attacks, reference, signal)
      signal.throwIfAborted()
      if (passage.kind === 'match') {
        rows.push({ choice, passage, song: reference })
        if (passage.nextInterval !== undefined) intervals.push(passage.nextInterval)
      } else rows.push({ choice, passage })
    } catch (error) {
      signal.throwIfAborted()
      rows.push({ choice, passage: { kind: 'failure', message: error.message } })
    }
  }
  const score = row => row.passage.hits?.total ?? -1
  rows.sort((a, b) => score(b) - score(a))
  return { kind: 'results', rows, evidence: { lastPitch: attacks.at(-1).pitch, intervals } }
}
