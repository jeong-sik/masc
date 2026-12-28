import { controllers, offsetIn, stripAt, valueAt, writtenBars } from '../score-mix.mjs'
import { mixOf } from './gp-mix-edit.mjs'

// A spliced passage can start long after its last volume mark. Remember
// the effective controller values as well as the points inside the cut.
// Keep clipboard data independent of later track or strip edits.
function sourceLanes(tree, score) {
  const rows = mixOf(tree)
  const bars = rows.length ? writtenBars(score) : []
  const lanes = score.tracks.map(t => Object.keys(controllers).map(kind => ({
    track: t.index, kind, base: stripAt(t, kind), points: [], bars,
  })))
  for (const point of rows) lanes[point.track].find(l => l.kind === point.kind).points.push(point)
  return lanes.flat()
}

function fragment(lane, start, end) {
  const { points, bars, kind, track } = lane
  const entry = { bar: start, position: 0 }
  const initial = valueAt(lane, entry)
  const before = points.findLast(p => p.bar < start)
  const after = points.find(p => p.bar >= end)
  const rows = points.filter(p => p.bar >= start && p.bar < end).map(p => ({ ...p }))
  const tick = p => bars[p.bar].tick + offsetIn(bars[p.bar], p.position)
  const onDownbeat = rows.length && tick(rows[0]) === bars[start].tick
  const through = before?.linear && (rows.length || after)
  if (!onDownbeat && through) rows.unshift({ ...entry, kind, track, value: initial, linear: true })
  const tail = rows.at(-1)
  if (tail?.linear) {
    // A new neighbour must not become the target of a previous fade.
    // The last tick belongs to this fragment, the next downbeat does not.
    const bar = end - 1
    const position = 1 - 1 / (bars[bar].end - bars[bar].tick)
    if (tick(tail) === bars[bar].end - 1) tail.linear = false
    else rows.push({ bar, position, kind, track, linear: false, value: valueAt(lane, { bar, position }) })
  }
  return { initial, onDownbeat: !!(onDownbeat || through), rows }
}

export function copyMixSpan(tree, score, start, end) {
  return sourceLanes(tree, score).map(lane => fragment(lane, start, end))
}

export function arrangeMix(tree, score, spans) {
  const lanes = sourceLanes(tree, score)
  const active = lanes.map(l => l.base)
  const result = []
  let offset = 0
  for (const { start, end, clip } of spans) {
    if (clip?.omit?.has('track')) {
      offset += end - start
      continue
    }
    for (const [index, lane] of lanes.entries()) {
      const part = clip ? clip.mix[index] : fragment(lane, start, end)
      const { initial, onDownbeat, rows } = part
      if (!onDownbeat && initial !== active[index]) {
        result.push({ track: lane.track, kind: lane.kind, bar: offset, position: 0, value: initial, linear: false })
      }
      for (const row of rows) result.push({ ...row, bar: row.bar - start + offset })
      active[index] = rows.at(-1)?.value ?? initial
    }
    offset += end - start
  }
  return result
}
