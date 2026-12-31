/** Flows along waving lines, as words along the lines of a poem.
 *
 * A flow begins at its source and its line goes on past its receivers, who hang over and under it in turn. A line of
 * the page is as long as its flows are: what is left stays empty, now on one side, now on the other. The next line
 * rises into the room the one above it left. Only who receives from whom decides where a thing stands. */
import type { Box } from '../look'
import type { SceneFlow, SceneReceiver } from '../scene'
import type { Region, Terminal } from './canvas'
import { rect } from './canvas-words'
import { needsQueueSpace } from './places'
import type { Point } from './rail'
import type { Route, Routes, Stop } from './routes'
import { skylineIn } from './skyline'

export interface Wave { readonly y: number; readonly swing: number; readonly phase: number; readonly length: number }
export const waveAt = (wave: Wave, x: number) => wave.y + wave.swing * Math.sin(2 * Math.PI * x / wave.length + wave.phase)

export interface Hanging extends Box {
  readonly stop: Stop
  readonly port: Terminal
  readonly over: boolean
  /** It has the room of a long queue. */
  readonly large: boolean
  /** What the way there goes round: it arrives on the side that is nearer to the source. */
  readonly centre: Point
  readonly radius: number
}

export interface Garland extends Box {
  readonly route: Route
  readonly source: Box
  readonly heart: Point
  readonly wave: Wave
  /** 1 goes to the right from its source, -1 to the left. */
  readonly heading: 1 | -1
  readonly places: readonly Hanging[]
  /** The rest of a flow that is longer than a line of the page. */
  readonly continued: boolean
}

/** A place, and in it the round that its way goes round: so far from its middle towards the source, and from its top. */
export interface Room { readonly width: number; readonly tall: number; readonly aside: number; readonly down: number; readonly radius: number }

export interface Measures {
  /** The room of a source, over and under the line. */
  readonly source: (route: Route, continued: boolean) => { readonly width: number; readonly above: number; readonly below: number }
  readonly place: Room
  readonly wide: Room
  /** Between the line and who hangs from it. */
  readonly lane: number
  readonly between: number
  readonly apart: number
  readonly swing: number
  readonly length: number
}

interface Word { readonly route: Route; readonly stops: readonly Stop[]; readonly width: number; readonly continued: boolean }
/** The next one on the other side of the line begins when so much of this one has passed. */
const OVERTAKE = 0.5
/** How much of the empty room of a line stands before its first flow. */
const INDENTS = [0.12, 0.88, 0.45, 0.7, 0.25]
/** Who had the room of a long queue keeps it while the queue is a little shorter, so that nobody after them moves. */
const largeIn = (garlands: readonly Garland[]): ReadonlySet<string> =>
  new Set(garlands.flatMap(g => g.places.flatMap(({ large, stop }) => large && stop.keeper ? [stop.keeper.name] : [])))

/** From the source on: who hangs over the line and who under it, each side with room for its own only. */
function* hangingFrom(stops: readonly Stop[], size: Measures, held: ReadonlySet<string>, start: number, limit: number) {
  const ends = [start, start]
  let next = start
  for (const [i, stop] of stops.entries()) {
    const side = i % 2, large = needsQueueSpace(stop.keeper, stop.keeper !== null && held.has(stop.keeper.name))
    const room = large ? size.wide : size.place, width = Math.min(room.width, limit), from = Math.max(next, ends[side] ?? start)
    ends[side] = from + width
    next = from + width * OVERTAKE
    yield { stop, side, large, from, width, room, end: Math.max(...ends) }
  }
}

function wordsOf(route: Route, size: Measures, held: ReadonlySet<string>, width: number): Word[] {
  const words: Word[] = []
  let at = 0
  do {
    const from = at, continued = from > 0
    const begin = Math.min(width, size.source(route, continued).width)
    let span = begin
    for (const { end } of hangingFrom(route.stops.slice(from), size, held, begin, width)) {
      if (at > from && end > width) break
      span = Math.min(width, end)
      at++
    }
    words.push({ route, stops: route.stops.slice(from, at), width: span, continued })
  } while (at < route.stops.length)
  return words
}

function linesOf(routes: Routes, size: Measures, held: ReadonlySet<string>, width: number): Word[][] {
  const lines: Word[][] = []
  let left = 0
  for (const route of routes.lines) for (const word of wordsOf(route, size, held, width)) {
    if (!lines.length || word.width + size.between > left) { lines.push([]); left = width + size.between }
    lines.at(-1)?.push(word)
    left -= word.width + size.between
  }
  return lines
}

/** The room is as deep as the flows need. It must be wide enough for the first source with one wide place beside it:
 * a narrower window shows the list instead (`look-size.ts`). `before` is what was drawn last. */
export function garlandsIn(routes: Routes, room: Pick<Box, 'x' | 'y' | 'width'>, size: Measures, before: readonly Garland[] = []) {
  const held = largeIn(before)
  const garlands: Garland[] = [], regions: Region[] = [], terminals: Terminal[] = []
  const skyline = skylineIn(room, size.apart)
  for (const [number, words] of linesOf(routes, size, held, room.width).entries()) {
    const free = room.width - words.reduce((sum, word) => sum + word.width, 0) - (words.length - 1) * size.between
    const wave = { y: 0, swing: size.swing, phase: number * 2.4, length: size.length }
    let x = room.x + free * (INDENTS[number % INDENTS.length] ?? 0) * (words.length > 1 ? 0.5 : 1)
    const gap = size.between + (words.length > 1 ? free * 0.5 / (words.length - 1) : 0)
    // First as if the line lay at 0, then down until nothing touches the lines above.
    const draft = words.map(({ route, stops, width, continued }) => {
      const heading = route.number % 3 === 2 ? -1 as const : 1 as const
      const own = size.source(route, continued), sourceWidth = Math.min(own.width, width)
      const start = heading === 1 ? x : x + width
      const middleOfSource = start + heading * sourceWidth / 2
      const heart = { x: middleOfSource, y: waveAt(wave, middleOfSource) }
      const source = rect(heart.x - sourceWidth / 2, heart.y - own.above, sourceWidth, own.above + own.below)
      const places = [...hangingFrom(stops, size, held, sourceWidth, width)].map(({ stop, side, large, from, width: w, room: { tall, aside, down, radius } }) => {
        const middle = start + heading * (from + w / 2)
        const over = (side + route.number) % 2 === 0, line = waveAt(wave, middle)
        const top = over ? line - size.lane - tall : line + size.lane
        const centre = { x: middle - heading * aside, y: top + down }
        return { stop, over, large, centre, radius, ...rect(middle - w / 2, top, w, tall) }
      })
      x += width + gap
      return { route, continued, heading, heart, source, places }
    })
    const drop = skyline.drop(draft.flatMap(({ source, places }) => [source, ...places]))
    const lower = <T extends { readonly y: number }>(thing: T): T => ({ ...thing, y: thing.y + drop })
    for (const { route, continued, heading, ...rest } of draft) {
      const source = lower(rest.source), { flow } = route
      const places: Hanging[] = rest.places.map(place => {
        const box = lower(place), { stop } = box
        const centre = lower(place.centre)
        return { ...box, centre, port: { flow, end: stop.receiver.end.key,
          ...rect(centre.x - heading * box.radius - 12, centre.y - 12, 24, 24) } }
      })
      skyline.put([source, ...places])
      regions.push({ ...source, kind: 'flow', flow })
      for (const { x: left, y, width, height, stop, port } of places) {
        terminals.push(port)
        const box = rect(left, y, width, height)
        regions.push(stop.keeper ? { ...box, kind: 'keeper', keeper: stop.keeper } : { ...box, kind: 'flow', flow })
      }
      const all = [source, ...places], left = Math.min(...all.map(b => b.x)), top = Math.min(...all.map(b => b.y))
      garlands.push({ route, continued, heading, source, places, heart: lower(rest.heart), wave: lower(wave),
        ...rect(left, top, Math.max(...all.map(b => b.x + b.width)) - left, Math.max(...all.map(b => b.y + b.height)) - top) })
    }
  }
  return { garlands, regions, terminals, bottom: skyline.bottom() }
}

/** From the heart along the line, then off it in a curl that comes to the port along the edge of who hangs there. */
export function trailTo({ heart, wave, heading }: Garland, { centre, radius }: Hanging, from = heart.x): Point[] {
  const end = { x: centre.x - heading * radius, y: centre.y }, leaves = end.x - heading * 40, points: Point[] = []
  for (let x = from; (leaves - x) * heading > 0; x += heading * 9) points.push({ x, y: waveAt(wave, x) })
  const a = { x: leaves, y: waveAt(wave, leaves) }, b = { x: leaves + heading * 30, y: waveAt(wave, leaves + heading * 30) }
  const e = { x: end.x, y: end.y + (b.y - end.y) * 0.6 }
  for (let i = 0; i <= 14; i++) {
    const t = i / 14, u = 1 - t
    const mix = (k: 'x' | 'y') => a[k] * u ** 3 + 3 * b[k] * t * u * u + 3 * e[k] * t * t * u + end[k] * t ** 3
    points.push({ x: mix('x'), y: mix('y') })
  }
  return points
}

/** Where the way to this place leaves the line. */
export const leavesAt = ({ heading }: Garland, { centre, radius }: Hanging) => centre.x - heading * (radius + 40)

export interface Limb {
  readonly place: Hanging
  /** The line from where the last way left it to where this one does, and all who are still ahead on it. */
  readonly stem: readonly Point[]
  readonly ahead: readonly Hanging[]
  /** From there to the port. */
  readonly branch: readonly Point[]
}
/** The line in pieces: it carries less after each way that leaves it. */
export function limbsOf(garland: Garland): Limb[] {
  const { heart, wave, heading, places } = garland
  let from = heart.x
  return places.map((place, i) => {
    const to = leavesAt(garland, place), stem: Point[] = []
    for (let x = from; (to - x) * heading > 0; x += heading * 6) stem.push({ x, y: waveAt(wave, x) })
    stem.push({ x: to, y: waveAt(wave, to) })
    from = to
    return { place, stem, ahead: places.slice(i), branch: trailTo(garland, place, to) }
  })
}

/** What a way shows of the day. `broken`: the flow is off, or nobody could read how much came. `bare`: nothing came.
 * `full`: something did. A way that carried nothing must not look like one that did. */
export type Traffic = 'broken' | 'bare' | 'full'
export function trafficOf(flow: Pick<SceneFlow, 'on'>, ahead: readonly { readonly stop: { readonly receiver: Pick<SceneReceiver, 'delivered'> } }[]): Traffic {
  if (!flow.on) return 'broken'
  const counts = ahead.map(({ stop }) => stop.receiver.delivered)
  if (counts.some(count => count !== null && count > 0)) return 'full'
  return counts.includes(null) ? 'broken' : 'bare'
}

/** What is known of how much a flow carried today: all of it, or as much as could be read. */
export const carriedBy = ({ delivered, receivers }: Pick<SceneFlow, 'delivered'> & { readonly receivers: readonly Pick<SceneReceiver, 'delivered'>[] }): number =>
  delivered ?? receivers.reduce((sum, one) => sum + (one.delivered ?? 0), 0)

/** What the ways of a picture are measured by. A flow that was read in part counts with that part, because its ways
 * are as wide as that part. */
export const mostCarried = (flows: readonly Parameters<typeof carriedBy>[0][]): number => Math.max(1, ...flows.map(carriedBy))

/** The point so far along a trail, 0 to 1. */
export function alongTrail(points: readonly Point[], advance: number): Point {
  const lengths = points.map((p, i) => { const q = points[i - 1]; return q ? Math.hypot(p.x - q.x, p.y - q.y) : 0 })
  let rest = lengths.reduce((sum, l) => sum + l, 0) * Math.max(0, Math.min(1, advance))
  for (const [i, length] of lengths.entries()) {
    const to = points[i], from = points[i - 1]
    if (to && from && length > 0 && rest <= length) {
      return { x: from.x + (to.x - from.x) * rest / length, y: from.y + (to.y - from.y) * rest / length }
    }
    rest -= length
  }
  return points.at(-1) ?? { x: 0, y: 0 }
}

/** Those without a line of their own, on lines that wave as well. */
export function strandsIn(routes: Routes, top: number, left: number, width: number, pitch: number, step: number, swing: number) {
  const across = Math.max(1, Math.floor(width / pitch)), room = width / across
  const regions = routes.others.map((keeper, i) => {
    const column = i % across, row = Math.floor(i / across)
    const y = top + swing + row * step + swing * Math.sin(column / across * Math.PI * 4)
    return { kind: 'keeper' as const, keeper, ...rect(left + column * room, y, room, step - 4) }
  })
  return { regions, bottom: top + Math.ceil(regions.length / across) * step + (regions.length ? 2 * swing : 0) }
}
