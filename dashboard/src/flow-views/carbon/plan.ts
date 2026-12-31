/** Sparks and their orbits. A flow is a spark, and its addresses stand on one orbit around it.
 *
 * Names stand outside their orbit, so that no line runs through a word. An orbit holds six at most: the rest of a
 * longer flow has a second, smaller spark after the first. Sparks fill rows, and the next row rises into the room that
 * the one above it left. */
import type { Layout, Region, Terminal, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { mostCarried, strandsIn } from '../kit/garland'
import { notices, type Point } from '../kit/rail'
import { routesOf, type Route, type Routes, type Stop } from '../kit/routes'
import { skylineIn } from '../kit/skyline'
import type { Box } from '../look'
import type { FlowScene } from '../scene'

export interface Moon extends Box {
  readonly stop: Stop
  readonly point: Point
  readonly label: Box
  readonly align: 'left' | 'right'
  readonly port: Terminal
  /** Its way on the orbit, in radians: from behind the moon before it to its own port. */
  readonly way: readonly [from: number, to: number]
}
export interface System {
  readonly route: Route
  readonly continued: boolean
  readonly heart: Point
  readonly rx: number
  readonly ry: number
  /** The room of the spark, its number and its name. */
  readonly core: Box
  readonly moons: readonly Moon[]
}
export interface Sky extends Layout {
  readonly routes: Routes
  readonly systems: readonly System[]
  readonly edge: ReturnType<typeof strandsIn>['regions']
  readonly start: number
  readonly peak: number
}

/** The round of a Keeper. */
export const MOON = 32
const LINES = 48, PORT = 24, PAD = 24, NOTE = 70, APART = 24, BETWEEN = 34
/** The words beside a round: as wide as the window leaves them, between these two. */
const WORDS = { least: 100, most: 150 }
/** Where the first six stand, in degrees. Nobody stands over or under a spark: a word there would lie on the orbit. */
const PLACES = [[196], [200, 336], [-33, 33, 184], [-34, 30, 150, 214], [-46, 3, 49, 150, 210], [-48, 0, 48, 132, 180, 228]] as const
const CROWD = PLACES.length
/** How much of the empty room of a row stands before its first spark. */
const INDENTS = [0.15, 0.85, 0.5, 0.7, 0.3] as const
/** Across and down from a spark to its orbit. */
const NARROW = [140, 118] as const, FULL = [152, 168] as const
const radians = (degrees: number) => degrees * Math.PI / 180

/** A point of the orbit. Zero is on the right, and it goes on downwards. */
export const onOrbit = ({ heart, rx, ry }: Pick<System, 'heart' | 'rx' | 'ry'>, a: number): Point =>
  ({ x: heart.x + rx * Math.cos(a), y: heart.y + ry * Math.sin(a) })

const union = (boxes: readonly Box[]): Box => {
  const x = Math.min(...boxes.map(b => b.x)), y = Math.min(...boxes.map(b => b.y))
  return rect(x, y, Math.max(...boxes.map(b => b.x + b.width)) - x, Math.max(...boxes.map(b => b.y + b.height)) - y)
}

/** The words are as wide as they can be with as many whole sparks beside each other as fit. */
function wordsIn(width: number) {
  for (const across of [4, 3, 2]) {
    const words = (width - (across - 1) * BETWEEN) / (2 * across) - FULL[0] - MOON - 8
    if (words >= WORDS.least) return Math.min(WORDS.most, words)
  }
  return WORDS.least
}

/** Around 0, 0. `turn` counts all sparks, also the ones that continue another: neighbours are mirrored. */
function systemOf(route: Route, stops: readonly Stop[], continued: boolean, turn: number, words: number): System {
  const scale = route.number === 1 && !continued ? 1.1 : 1, [w, h] = stops.length > 4 ? FULL : NARROW
  const heart = { x: 0, y: 0 }, rx = w * scale, ry = h * scale, orbit = { heart, rx, ry }
  const places: readonly number[] = PLACES[stops.length - 1] ?? []
  const angles = places.map(place => radians(((turn & 1 ? 180 - place : place) * (turn & 2 ? -1 : 1) + 720) % 360)).sort((a, b) => a - b)
  /** How far along the orbit so many pixels are, at this angle. */
  const reach = (a: number, pixels: number) => pixels / Math.hypot(rx * Math.sin(a), ry * Math.cos(a))
  const moons = stops.flatMap((stop, i): Moon[] => {
    const a = angles[i], last = angles.at(i - 1)
    if (a === undefined || last === undefined) return []
    const point = onOrbit(orbit, a), left = Math.cos(a) < 0
    const label = rect(left ? point.x - MOON - 8 - words : point.x + MOON + 8, point.y - LINES / 2, words, LINES)
    const to = a - reach(a, MOON + PORT / 2 + 1), behind = last - (last >= a ? 2 * Math.PI : 0)
    const from = Math.max(behind + reach(behind, MOON + 6), to - radians(84)), at = onOrbit(orbit, to)
    const port = { flow: route.flow, end: stop.receiver.end.key, ...rect(at.x - PORT / 2, at.y - PORT / 2, PORT, PORT) }
    return [{ stop, point, label, align: left ? 'right' : 'left', port, way: [from, to],
      ...union([rect(point.x - MOON, point.y - MOON, 2 * MOON, 2 * MOON), label]) }]
  })
  return { route, continued, heart, rx, ry, moons, core: rect(-82 * scale, -92 * scale, 164 * scale, 184 * scale) }
}

const boxesOf = ({ core, moons, heart, rx, ry }: System): Box[] =>
  [core, ...moons, ...(moons.length ? [rect(heart.x - rx * 0.8, heart.y - ry, rx * 1.6, 2 * ry), rect(heart.x - rx, heart.y - ry * 0.7, 2 * rx, 1.4 * ry)] : [])]

function moved(system: System, dx: number, dy: number): System {
  const by = <T extends Point>(thing: T): T => ({ ...thing, x: thing.x + dx, y: thing.y + dy })
  return { ...system, heart: by(system.heart), core: by(system.core), moons: system.moons.map(moon =>
    ({ ...by(moon), point: by(moon.point), label: by(moon.label), port: by(moon.port) })) }
}

export function skyOf(scene: FlowScene, view: View, before: Sky | null = null): Sky {
  const routes = routesOf(scene, before?.routes ?? null), width = view.width - 2 * PAD
  const notes = notices(scene.asks, rect(PAD, 46, width, NOTE), 372, 18), start = 46 + (notes.height || 12) + 26
  const words = wordsIn(width)
  let turn = 0
  const drafts = routes.lines.flatMap(route => Array.from({ length: Math.max(1, Math.ceil(route.stops.length / CROWD)) }, (_, i) =>
    systemOf(route, route.stops.slice(i * CROWD, (i + 1) * CROWD), i > 0, turn++, words)))
  const rows: { readonly system: System; readonly room: Box }[][] = []
  let left = 0
  for (const system of drafts) {
    const room = union(boxesOf(system))
    if (!rows.length || room.width > left) { rows.push([]); left = width }
    rows.at(-1)?.push({ system, room })
    left -= room.width + BETWEEN
  }
  const edgeAt = (y: number) => strandsIn(routes, y, PAD, width, 104, 78, 8)
  const lay = (from: number) => {
    const skyline = skylineIn({ x: PAD, y: from, width }, APART), systems: System[] = []
    for (const [number, row] of rows.entries()) {
      const free = width - row.reduce((sum, { room }) => sum + room.width, 0) - (row.length - 1) * BETWEEN
      const gap = BETWEEN + (row.length > 1 ? free * 0.6 / (row.length - 1) : 0)
      let x = PAD + free * (INDENTS[number % INDENTS.length] ?? 0) * (row.length > 1 ? 0.4 : 1)
      const draft = row.map(({ system, room }) => {
        const at = moved(system, x - room.x, 0)
        x += room.width + gap
        return at
      })
      const drop = skyline.drop(draft.flatMap(boxesOf))
      for (const system of draft) {
        const down = moved(system, 0, drop)
        skyline.put(boxesOf(down))
        systems.push(down)
      }
    }
    return { systems, edge: edgeAt(skyline.bottom() + (systems.length ? 34 : 66)) }
  }
  let sky = lay(start)
  // What is left over goes above and below, so that a few sparks do not hang from the top.
  const spare = view.height - sky.edge.bottom - 20
  if (spare > 1 && sky.systems.length) sky = lay(start + Math.min(110, spare / 2))
  const { systems, edge } = sky
  const regions: Region[] = [
    ...systems.map(({ route, core }) => ({ kind: 'flow' as const, flow: route.flow, ...core })),
    ...systems.flatMap(({ route, moons }) => moons.map(({ stop, x, y, width: wide, height }): Region => stop.keeper
      ? { kind: 'keeper', keeper: stop.keeper, ...rect(x, y, wide, height) } : { kind: 'flow', flow: route.flow, ...rect(x, y, wide, height) })),
    ...edge.regions, ...notes.regions,
  ]
  return { routes, systems, edge: edge.regions, start, regions, terminals: systems.flatMap(s => s.moons.map(moon => moon.port)),
    peak: mostCarried(routes.lines.map(line => line.flow)), height: Math.max(view.height, edge.bottom + 20) }
}
