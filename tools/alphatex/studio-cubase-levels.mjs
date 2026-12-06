// What one Cubase track plays over a range of ticks, as a level per column,
// read from the waveform summaries of its audio files. A Keeper reads it as
// numbers: where the beats fall, where it is silent, where it grows louder.
import { eventGain, stacked } from './studio-web/cubase-event-details.mjs'
import { inspectCubaseProject } from './studio-web/cubase-project.mjs'
import { secondsAtTick, tickAtSeconds } from './studio-web/cubase-timeline.mjs'
import { decodeSummary, summaryFrames } from './studio-web/cubase-wave-summary.mjs'

export const maxColumns = 256
const invalid = message => { throw Object.assign(new Error(message), { studioCode: 'invalid' }) }
// Levels are given to a tenth of a decibel.
const decibels = value => value > 0 ? Math.round(200 * Math.log10(value)) / 10 : null
// A clip names a file and the rate it counts its frames at; the same file at
// another rate is another reading.
const clipKey = clip => clip.folder + '\0' + clip.file + '\0' + clip.secondsPerSample

// Why a stretch gives no level: the layer of its event, or of its part,
// could not be read, so what lies on top there is not known; or the part's
// events were not all read, so what it plays is not known.
const eventUnknown = event => event.layer !== null ? null
  : { key: clipKey(event.clip) + '\0details', entry: { file: event.clip.file, status: 'details' } }
const partUnknown = part => part.layer !== null && part.eventsComplete ? null
  : { key: '\0part\0' + part.name, entry: { part: part.name, status: 'details' } }

// The audio a track plays, bottom first in the order Cubase stacks it
// (stacked): its audio events, and for each audio part its window and the
// events inside it. Only the top one sounds. As Cubase mixdowns show:
// - a muted event sounds nothing and still covers what lies under it;
// - a part covers its whole window, also where no event of it plays, and
//   its events lie on it in their own order;
// - a muted part plays nothing and covers nothing.
export function playedAudio(track, tempo) {
  const played = []
  const add = (item, from, to) => { if (to > from) played.push({ ...item, from, to }) }
  const end = (event, at) => tickAtSeconds(tempo, secondsAtTick(tempo, at) + event.length * event.clip.secondsPerSample)
  for (const event of stacked(track.events)) {
    if (event.type === 'audio') add({ event, at: event.start, silent: event.muted, unknown: eventUnknown(event) }, event.start, end(event, event.start))
    if (event.type === 'audio-part' && !event.muted) {
      const from = event.start, to = event.start + event.length, unknown = partUnknown(event)
      add({ event: null, at: from, silent: true, unknown }, from, to)
      for (const inner of stacked(event.events)) {
        const at = event.start - event.offset + inner.start
        add({ event: inner, at, silent: inner.muted, unknown: unknown ?? eventUnknown(inner) }, Math.max(at, from), Math.min(end(inner, at), to))
      }
    }
  }
  return played
}

// The spans of [start, end) where one event sounds, the top one of those
// playing there, in time order. Neighbouring spans of one event are joined,
// so an event it hides changes nothing. A sweep over the events' edges keeps
// those playing in a heap by their order.
export function soundingSpans(played, start, end) {
  const edges = []
  played.forEach((p, i) => {
    const from = Math.max(p.from, start), to = Math.min(p.to, end)
    if (to > from) edges.push({ at: from, i, on: true }, { at: to, i, on: false })
  }
  )
  edges.sort((a, b) => a.at - b.at)
  const heap = [], live = new Uint8Array(played.length), spans = []
  const swap = (a, b) => { [heap[a], heap[b]] = [heap[b], heap[a]] }
  const push = i => {
    heap.push(i)
    for (let c = heap.length - 1, p; c > 0 && heap[p = (c - 1) >> 1] < heap[c]; c = p) swap(p, c)
  }
  const pop = () => {
    const last = heap.pop()
    if (!heap.length) return
    heap[0] = last
    for (let c = 0; ;) {
      const l = 2 * c + 1, r = l + 1
      let m = c
      if (l < heap.length && heap[l] > heap[m]) m = l
      if (r < heap.length && heap[r] > heap[m]) m = r
      if (m === c) return
      swap(m, c)
      c = m
    }
  }
  for (let k = 0; k < edges.length;) {
    const at = edges[k].at
    for (; k < edges.length && edges[k].at === at; k++) {
      live[edges[k].i] = edges[k].on ? 1 : 0
      if (edges[k].on) push(edges[k].i)
    }
    while (heap.length && !live[heap[0]]) pop()
    const next = k < edges.length ? edges[k].at : end
    if (!heap.length || next <= at) continue
    const top = played[heap[0]], last = spans.at(-1)
    if (last?.played === top && last.to === at) last.to = next
    else spans.push({ played: top, from: at, to: next })
  }
  return spans
}

// The highest gain an event plays at between two frames of it: at either
// end, or where a fade-in ends or a fade-out starts between them.
function highestGain(event, from, to) {
  const turns = [event.fadeIn?.length, event.fadeOut && event.length - event.fadeOut.length].filter(t => t > from && t < to)
  return Math.max(...[from, to, ...turns].map(at => eventGain(event, at)))
}

// The peak and the energy (squared level times seconds) of one event over
// frames [fx, fy) of its file. With a whole block in the span, a block's
// peak counts where its largest sample lies, so a click shows in the column
// it sounds in, at the gain of that frame; a span starts at the frame its
// first instant falls in (a local click track starts each click there, 16
// of 16). A span holding no whole block cannot tell where in a block a
// sound lies, so there every block it touches counts, at the span's highest
// gain. The energy counts only the frames played, at each block's gain.
function spanLevels(event, summary, fx, fy) {
  const firstFrame = Math.floor(fx), endFrame = Math.floor(fy)
  const first = Math.max(0, Math.floor(fx / summaryFrames)), last = Math.min(summary.min.length, Math.ceil(fy / summaryFrames))
  const whole = Math.ceil(fx / summaryFrames) < Math.floor(fy / summaryFrames)
  const period = event.clip.secondsPerSample
  let peak = 0, energy = 0
  for (let k = first; k < last; k++) {
    const from = Math.max(fx, k * summaryFrames), to = Math.min(fy, (k + 1) * summaryFrames, summary.frames)
    if (to > from) energy += summary.rms[k] ** 2 * (to - from) * period * eventGain(event, (from + to) / 2 - event.offset) ** 2
    const size = Math.max(-summary.min[k], summary.max[k]), at = k * summaryFrames + summary.peakAt[k]
    if (!whole) peak = Math.max(peak, size * highestGain(event, fx - event.offset, fy - event.offset))
    else if (at >= firstFrame && at < endFrame) peak = Math.max(peak, size * eventGain(event, at - event.offset))
  }
  return { peak, energy }
}

// For each column of [start, end): the peak and RMS level in dB of what the
// track plays there, null where no sound is placed. The RMS spreads each
// block's energy evenly over its frames, so a column beside a loud block may
// show a little. `summaryOf` gives a clip's decoded summary, or null when
// there is none; a column that plays a file without one, or where what lies
// on top is unknown, says so and gives no level.
export function trackLevels(spans, tempo, { start, end, columns }, summaryOf) {
  const seconds = tick => secondsAtTick(tempo, tick)
  const out = []
  let s = 0
  for (let c = 0; c < columns; c++) {
    const a = start + (end - start) * c / columns, b = start + (end - start) * (c + 1) / columns
    while (s < spans.length && spans[s].to <= a) s++
    let peak = 0, energy = 0, unread = false
    for (let i = s; i < spans.length && spans[i].from < b; i++) {
      const { played: { event, at, silent, unknown }, from, to } = spans[i]
      if (unknown) { unread = true; continue }
      if (silent) continue
      const summary = summaryOf(event.clip)
      if (!summary) { unread = true; continue }
      const origin = seconds(at), period = event.clip.secondsPerSample
      const frame = tick => event.offset + (seconds(tick) - origin) / period
      const levels = spanLevels(event, summary, frame(Math.max(from, a)), frame(Math.min(to, b)))
      peak = Math.max(peak, levels.peak)
      energy += levels.energy
    }
    const rms = Math.sqrt(energy / (seconds(b) - seconds(a)))
    out.push({ tick: Math.round(a * 1000) / 1000, ...(unread ? { unread: true } : { peak_db: decibels(peak), rms_db: decibels(rms) }) })
  }
  return out
}

// One audio track's levels over a range of a stored CPR. `summaryFor` gives
// a file's summary as the waves command does. Only files that sound in the
// range are read, and at most one missing summary is made per read, as the
// waves command makes one per request; the rest are `pending`.
export async function cubaseTrackLevels(original, request, summaryFor) {
  const { track: index, start_tick: start, end_tick: end, columns } = request
  if (!Number.isInteger(columns) || columns < 1 || columns > maxColumns) invalid(`Choose 1 to ${maxColumns} columns`)
  if (!(Number.isFinite(start) && Number.isFinite(end) && start >= 0 && start < end)) invalid('Choose a range with start_tick before end_tick')
  const doc = inspectCubaseProject(new Uint8Array(original.buffer, original.byteOffset, original.byteLength), 'project.cpr')
  if (!doc.tempo) invalid('The tempo of this Cubase project could not be read')
  const track = Number.isInteger(index) ? doc.tracks[index] : undefined
  if (!track) invalid('Choose a track index from inspect')
  if (track.kind !== 'Audio') invalid('Choose an audio track')
  const spans = soundingSpans(playedAudio(track, doc.tempo), start, end)
  const summaries = new Map(), unread = new Map()
  let made = false
  for (const { played: { event, silent, unknown } } of spans) {
    if (unknown) { unread.set(unknown.key, unknown.entry); continue }
    if (silent) continue
    const key = clipKey(event.clip)
    if (summaries.has(key)) continue
    const read = await summaryFor({ folder: event.clip.folder, file: event.clip.file, seconds_per_sample: event.clip.secondsPerSample }, { make: !made })
    made ||= read.made === true
    summaries.set(key, read.status === 'ready' ? decodeSummary(read.bytes) : null)
    if (read.status !== 'ready') unread.set(key, { file: event.clip.file, status: read.status })
  }
  return { track: { index, name: track.name, kind: track.kind }, start_tick: start, end_tick: end,
    columns: trackLevels(spans, doc.tempo, { start, end, columns }, clip => summaries.get(clipKey(clip))), unread: [...unread.values()] }
}
