/** The 14px pointer stroke needs room on both sides of a wire. */
const pitch = 16
/** A stop label is 20px high, plus its border. */
const padding = 12

export interface CableLane {
  readonly index: number
  readonly count: number
}

export const singleLane: CableLane = { index: 0, count: 1 }

export function laneOffset(lane: CableLane, room: number) {
  if (lane.count === 1) return 0
  const step = Math.min(pitch, Math.max(0, room) / (lane.count - 1))
  return (lane.index - (lane.count - 1) / 2) * step
}

export function shelfLaneY(lane: CableLane, top: number, bottom: number) {
  return (top + bottom) / 2 + laneOffset(lane, bottom - top - 2 * padding)
}

interface Socket {
  readonly point: { readonly x: number; readonly y: number }
  readonly shelf: 'top' | 'bot'
}

interface Span {
  readonly id: string
  readonly start: number
  readonly end: number
  readonly startsAtTop: boolean
}

/**
 * Interval partitioning along the banks. An end shared with another start
 * is still occupied (a fan-out). A break in the spans starts an independent
 * set of lanes, so a busy group cannot push a distant wire to the edge.
 * The returned map leaves paint and keyboard order to the caller.
 */
export function cableLanes(
  sockets: ReadonlyMap<string, Socket>,
  cables: readonly { id: string; fromJack: string; toJack: string }[],
  axis: 'x' | 'y',
) {
  const spans: Span[] = []
  for (const { id, fromJack, toJack } of cables) {
    const from = sockets.get(fromJack)
    const to = sockets.get(toJack)
    if (!from || !to) continue
    const a = from.point[axis]
    const b = to.point[axis]
    spans.push({ id, start: Math.min(a, b), end: Math.max(a, b), startsAtTop: (a <= b ? from : to).shelf === 'top' })
  }
  spans.sort((a, b) => a.start - b.start || a.end - b.end || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))

  let peak = 0
  const byId = new Map<string, CableLane>()
  for (let first = 0; first < spans.length;) {
    // Count simultaneous spans, not all the wires in a connected group.
    const ends: number[] = []
    let next = first
    let right = spans[first]!.end
    while (next < spans.length && spans[next]!.start <= right) {
      const { start, end } = spans[next++]!
      right = Math.max(right, end)
      const free = ends.findIndex(x => x < start)
      if (free === -1) ends.push(end)
      else ends[free] = end
    }
    const count = ends.length
    peak = Math.max(peak, count)
    ends.fill(-Infinity)
    // Take the farthest free lane from the starting bank. A shorter
    // branch of a fan then turns towards its receiver before a longer one.
    for (let i = first; i < next; i++) {
      const { id, start, end, startsAtTop } = spans[i]!
      // The first pass reserved a slot for every simultaneous interval.
      let index = startsAtTop ? count - 1 : 0
      while (ends[index]! >= start) index += startsAtTop ? -1 : 1
      ends[index] = end
      byId.set(id, { index, count })
    }
    first = next
  }
  return { byId, height: 2 * padding + Math.max(0, peak - 1) * pitch }
}
