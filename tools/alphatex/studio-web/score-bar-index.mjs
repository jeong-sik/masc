import { meterSegments } from '../meter-bars.mjs'

// The score, the range selector and printing address the same performed
// measures. A run holds one GP visit or a stretch of regular MIDI bars.
// Only the last bar of a regular run can end early at a meter change.
function buildBarIndex({ bars, meters, ppq }, horizon) {
  const runs = []
  let count = 0, section = 0
  function add(at, until, number, size = 1, length = until - at) {
    if (!Number.isSafeInteger(at) || !Number.isSafeInteger(until) || at >= until) return
    if ((runs.at(-1)?.until ?? 0) !== at) section++
    runs.push({ at, until, number, first: count, size, length, section })
    count += size
  }
  let written = 0
  for (const bar of bars ?? []) {
    if (written >= horizon) break
    if (bar.tick !== written || !Number.isSafeInteger(bar.end) || bar.end <= written) return null
    add(written, bar.end, bar.index + 1)
    written = bar.end
  }
  if (written < horizon) {
    const segments = meterSegments(meters)
    let number = 1
    for (const [i, meter] of segments.entries()) {
      if (meter.tick >= horizon) break
      const boundary = segments[i + 1]?.tick ?? Infinity
      const unit = meter.numerator * ppq * 4
      const length = unit / meter.denominator
      const barsTo = tick => (tick - meter.tick) * meter.denominator / unit
      const tickOf = index => meter.tick + index * unit / meter.denominator
      const size = Math.ceil(barsTo(Math.min(horizon, boundary)))
      if (!Number.isSafeInteger(size) || size < 1) return null
      if (boundary > written) {
        let first = Math.max(0, Math.floor(barsTo(written)))
        // A pickup may put the last GP release inside a MIDI bar. Use
        // only the remaining time, never a second copy of the written beat.
        if (tickOf(first) < written) {
          add(written, Math.min(boundary, tickOf(first + 1)), number + first)
          first++
        }
        if (first < size) {
          const until = Math.min(boundary, tickOf(size))
          if (Number.isInteger(length)) add(tickOf(first), until, number + first, size - first, length)
          // A fractional length cannot have two integer endpoints. Only
          // a shortened last bar at the next signature might still fit.
          else add(tickOf(size - 1), until, number + size - 1)
        }
      }
      // Unaddressable bars still count towards the printed bar numbers.
      number += size
    }
  }
  if (!count) return null

  function runAt(value, field) {
    let low = 0, high = runs.length
    while (low + 1 < high) {
      const middle = Math.floor((low + high) / 2)
      if (value < runs[middle][field]) high = middle
      else low = middle
    }
    return runs[low]
  }
  function measure(run, offset) {
    const startTick = run.at + run.length * offset
    return { startTick, endTick: Math.min(startTick + run.length, run.until), bar: run.number + offset }
  }
  function byTick(tick) {
    if (!Number.isFinite(tick)) return null
    const at = Math.max(0, Math.min(horizon - 1, Math.floor(tick)))
    const run = runAt(at, 'at')
    if (at < run.at || at >= run.until) return null
    const offset = Math.floor((at - run.at) / run.length)
    return { index: run.first + offset, section: run.section, measure: measure(run, offset) }
  }
  function byNumber(number) {
    // A printed GP number can denote more than one occurrence.
    if (bars?.length) return null
    const run = runAt(number, 'number'), offset = number - run.number
    return offset < 0 || offset >= run.size ? null : { section: run.section, measure: measure(run, offset) }
  }
  function byIndex(index) {
    const run = runAt(index, 'first')
    return measure(run, index - run.first)
  }
  return { count, starts: runs.map(run => run.first), incomplete: section > 0 || runs.at(-1).until < horizon,
    byTick, byIndex, byNumber }
}

// Timing edits replace the source arrays. Share the index when the player
// advances one beat or the printer asks for the next occurrence.
const indexes = new WeakMap()
export function scoreBarIndex(song, horizon) {
  if (!Number.isSafeInteger(horizon) || horizon < 1) return null
  const { bars, meters, ppq } = song
  const previous = indexes.get(song)
  if (previous && previous.horizon === horizon && previous.bars === bars &&
      previous.meters === meters && previous.ppq === ppq) return previous.value
  const value = buildBarIndex(song, horizon)
  indexes.set(song, { horizon, bars, meters, ppq, value })
  return value
}
