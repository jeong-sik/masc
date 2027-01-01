/** The 14px pointer stroke needs room on both sides of a wire. */
const pitch = 16
/** A stop label is 20px high, plus its border. */
const padding = 12

export interface CableLane {
  readonly index: number
  readonly count: number
  readonly verticalX?: number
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

export interface ShelfScroll {
  readonly left: number
  readonly max: number
}

interface Socket {
  readonly point: { readonly x: number; readonly y: number }
  readonly scroll?: ShelfScroll
  readonly shelf: 'top' | 'bot'
}

interface Span {
  readonly id: string
  readonly start: number
  readonly end: number
  readonly startsAtTop: boolean
}

// A horizontal arrow needs the width of its polygon and outline. When
// even the whole flat part is shorter, carry it on a vertical section.
const arrowWidth = 12

type Vertical = { id: string; x: number }

function separateVertical(wires: Vertical[], lanes: Map<string, CableLane>, width: number) {
  const place = (id: string, x: number) => lanes.set(id, { ...lanes.get(id)!, verticalX: x })
  const visible: Vertical[] = []
  for (const wire of wires) {
    if (wire.x >= 0 && wire.x <= width) visible.push(wire)
    else place(wire.id, wire.x) // Keep a scrolled-out pair off screen.
  }
  visible.sort((a, b) => a.x - b.x || compareId(a, b))
  const inset = Math.min(padding, width / 2)
  const step = Math.min(pitch, (width - 2 * inset) / Math.max(1, visible.length - 1))
  // Subtracting i * step turns the spacing constraint into sorted order.
  // Pool adjacent violations to minimize the total squared displacement:
  // spreading a stack can bring it into contact with the next stack.
  const groups: { base: number; count: number }[] = []
  for (const [i, { x }] of visible.entries()) {
    let base = x - i * step
    let count = 1
    while (groups.length && groups[groups.length - 1]!.base > base) {
      const previous = groups.pop()!
      base = (previous.base * previous.count + base * count) / (previous.count + count)
      count += previous.count
    }
    groups.push({ base, count })
  }
  let i = 0
  const limit = width - inset - (visible.length - 1) * step
  for (const { base, count } of groups) {
    const start = Math.max(inset, Math.min(base, limit))
    for (let n = 0; n < count; n++, i++) place(visible[i]!.id, start + i * step)
  }
}

function compareId(a: { id: string }, b: { id: string }) {
  return a.id < b.id ? -1 : a.id > b.id ? 1 : 0
}

/**
 * Interval partitioning along the banks. An end shared with another start
 * is still occupied (a fan-out). A break in the spans starts an independent
 * set of lanes, so a busy group cannot push a distant wire to the edge.
 * The returned map leaves paint and keyboard order to the caller.
 */
function partition(spans: Span[], byId?: Map<string, CableLane>) {
  spans.sort((a, b) => a.start - b.start || a.end - b.end || compareId(a, b))
  let peak = 0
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
    if (!byId) { first = next; continue }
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
  return 2 * padding + Math.max(0, peak - 1) * pitch
}

export function cableLanes(
  sockets: ReadonlyMap<string, Socket>,
  cables: readonly { id: string; fromJack: string; toJack: string }[],
  axis: 'x' | 'y',
  width = Infinity,
) {
  const spans: Span[] = []
  const vertical: Vertical[] = []
  const reachable: Span[] = []
  let scrollable = false
  for (const { id, fromJack, toJack } of cables) {
    const from = sockets.get(fromJack)
    const to = sockets.get(toJack)
    if (!from || !to) continue
    const a = from.point[axis]
    const b = to.point[axis]
    const startsAtTop = (a <= b ? from : to).shelf === 'top'
    spans.push({ id, start: Math.min(a, b), end: Math.max(a, b), startsAtTop })
    if (axis === 'x') {
      if (from.shelf !== to.shelf && Math.abs(a - b) / 2 < arrowWidth) {
        vertical.push({ id, x: (a + b) / 2 })
      }
      // Every visible span stays inside this interval at any scroll position.
      // Reserve its peak once, so sliding one shelf never compresses the
      // pointer strokes or changes the height of the corridor.
      const u = a + (from.scroll?.left ?? 0)
      const v = b + (to.scroll?.left ?? 0)
      const fromTravel = from.scroll?.max ?? 0
      const toTravel = to.scroll?.max ?? 0
      scrollable ||= fromTravel > 0 || toTravel > 0
      const start = Math.min(u - fromTravel, v - toTravel)
      reachable.push({ id, start, end: Math.max(u, v), startsAtTop })
    }
  }
  const byId = new Map<string, CableLane>()
  const height = partition(spans, byId)
  separateVertical(vertical, byId, width)
  return { byId, height: scrollable ? partition(reachable) : height }
}
