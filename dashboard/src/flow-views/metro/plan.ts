/** A map of addresses, drawn as transit maps are: lines run level or at 45 degrees, and the paper around them stays
 * empty. Rails reserve the same space for a quiet and a busy station. A line that is too long goes on below. */
import type { Layout, Terminal, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { notices, type Point } from '../kit/rail'
import { routesOf, type Route, type Routes, type Stop } from '../kit/routes'
import { skylineIn } from '../kit/skyline'
import type { Box } from '../look'
import type { FlowScene, SceneKeeper } from '../scene'

export interface Station {
  readonly stop: Stop
  readonly box: Box
  readonly point: Point
  readonly port: Terminal
}
export interface Strip extends Box {
  readonly route: Route
  readonly first: boolean
  readonly last: boolean
  readonly reverse: boolean
  readonly start: Point
  /** Where the line goes on, when this is not its end. */
  readonly next: Point | null
  readonly stations: readonly Station[]
}

export interface MapPage extends Layout {
  readonly routes: Routes
  readonly legend: Box
  readonly key: readonly { readonly route: Route; readonly box: Box }[]
  readonly strips: readonly Strip[]
  readonly terminals: readonly Terminal[]
  readonly free: readonly (Box & { readonly keeper: SceneKeeper })[]
  readonly above: number
  /** What the lines are drawn on. */
  readonly paper: Box
}

const PAD = 12, LINE = 50, LEAD_ROW = 78
/** Across: the name of a line, one station, and what is left behind the last. */
const NAME = 124, CELL = 144, TAIL = 22
/** Down: what one step of a line rises, and a station over and under its line. */
const RISE = 46, OVER = 50, UNDER = 74
/** From the middle of a station to the port on the line before it. */
const PORT = 49
/** How high each stop of a line lies, from its number on. Lines with neighbouring numbers never run alike. */
const SHAPES = [[1, 1, 0, 0, 1, 1, 2], [0, 1, 1, 2, 2, 1, 1], [2, 2, 1, 0, 0, 1, 1], [0, 0, 1, 1, 0, 0, 1], [1, 0, 0, 1, 2, 2, 1]] as const
/** How much of the empty room of a row stands before its first line. */
const INDENTS = [0, 0.8, 0.35, 1, 0.15] as const

interface Section {
  readonly route: Route
  readonly first: boolean
  readonly last: boolean
  readonly reverse: boolean
  readonly width: number
  readonly stops: readonly Stop[]
}

const widthOf = (stations: number) => NAME + stations * CELL + TAIL

/** Split only at station boundaries. */
function rowsOf(lines: readonly Route[], room: number, capacity: number): readonly Section[][] {
  const rows: Section[][] = []
  let left = 0
  for (const route of lines) for (let i = 0; i < route.stops.length; i += capacity) {
    const stops = route.stops.slice(i, i + capacity), width = Math.min(room, widthOf(stops.length))
    if (width > left) { rows.push([]); left = room }
    rows.at(-1)?.push({ route, first: i === 0, last: i + capacity >= route.stops.length, width, stops, reverse: i / capacity % 2 === 1 })
    left -= width
  }
  return rows
}

export function mapOf(scene: FlowScene, view: View, before: MapPage | null = null): MapPage {
  const routes = routesOf(scene, before?.routes ?? null)
  const legendW = Math.round(Math.min(314, view.width * 0.225))
  const left = PAD + legendW + PAD, width = view.width - left - PAD
  const asks = notices(scene.asks, rect(left, PAD, width, 54), 352, 8)
  const regions = [...asks.regions], terminals: Terminal[] = []
  const above = 2 * PAD + Math.max(54, asks.height)
  const lineH = Math.max(48, Math.min(LINE + 6, (view.height - above - PAD - LEAD_ROW) / Math.max(1, routes.lines.length - 1)))
  const legend = rect(PAD, above, legendW, routes.lines.length ? LEAD_ROW + lineH * (routes.lines.length - 1) : 0)
  const key = routes.lines.map((route, i) => {
    const y = i === 0 ? above : above + LEAD_ROW + (i - 1) * lineH
    const box = rect(PAD, y, legendW, i === 0 ? LEAD_ROW : lineH)
    regions.push({ kind: 'flow', flow: route.flow, ...box })
    return { box, route }
  })

  const strips: Strip[] = [], paper = rect(left, above, width, view.height - above), skyline = skylineIn(paper, 14)
  const capacity = Math.max(1, Math.floor((width - NAME - TAIL) / CELL)), full = Math.min(width, widthOf(capacity))
  for (const [number, sections] of rowsOf(routes.lines, width, capacity).entries()) {
    // The parts of one long line stand under each other, so that it turns at the edge and goes straight down.
    const long = sections.find(part => !part.first || !part.last), row = long?.reverse ? [...sections].reverse() : sections
    const free = Math.max(0, (long ? full : width) - row.reduce((sum, part) => sum + part.width, 0))
    const between = row.length > 1 ? free / 2 / (row.length - 1) : 0, before = free - between * (row.length - 1)
    let x = left + before * (long ? long.reverse ? 1 : 0 : INDENTS[number % INDENTS.length] ?? 0)
    // First as if the row began at 0, then down until it stands clear of the lines above.
    const draft = row.map(part => {
      const { route, reverse, stops, width: wide } = part, from = x, cell = Math.min(CELL, (wide - NAME - TAIL) / stops.length)
      const shape = SHAPES[route.number % SHAPES.length] ?? SHAPES[0], level = (i: number) => (shape[i % shape.length] ?? 0) * RISE
      const at = (d: number) => from + (reverse ? wide - d : d)
      x += wide + between
      const start = { x: at(NAME / 2), y: level(0) }
      const name = rect(start.x - NAME / 2, start.y - 30, NAME, 30 + UNDER)
      const stations = stops.map((stop, i) => {
        const point = { x: at(NAME + (i + 0.5) * cell), y: level(i + 1) }
        return { stop, point, box: rect(point.x - cell / 2, point.y - OVER, cell, OVER + UNDER) }
      })
      return { ...part, x: from, start, name, stations }
    })
    const down = skyline.drop(draft.flatMap(({ name, stations }) => [name, ...stations.map(s => s.box)]))
    const lower = <T extends { readonly y: number }>(thing: T): T => ({ ...thing, y: thing.y + down })
    for (const { route, first, last, reverse, x: from, width: wide, ...part } of draft) {
      const start = lower(part.start), name = lower(part.name)
      const stations = part.stations.map(({ stop, ...site }): Station => {
        const box = lower(site.box), point = lower(site.point)
        const port = { flow: route.flow, end: stop.receiver.end.key,
          ...rect(point.x + (reverse ? PORT : -PORT) * Math.min(1, box.width / CELL) - 12, point.y - 12, 24, 24) }
        terminals.push(port)
        regions.push(stop.keeper ? { kind: 'keeper', keeper: stop.keeper, ...box } : { kind: 'flow', flow: route.flow, ...box })
        return { box, point, port, stop }
      })
      regions.push({ kind: 'flow', flow: route.flow, ...name })
      const boxes = [name, ...stations.map(s => s.box)], top = Math.min(...boxes.map(b => b.y))
      skyline.put(boxes)
      strips.push({ route, first, last, reverse, start, stations, next: null,
        ...rect(from, top, wide, Math.max(...boxes.map(b => b.y + b.height)) - top) })
    }
  }
  const linked = strips.map((strip, i) => {
    const after = strips.find((s, n) => n > i && s.route === strip.route)
    return after ? { ...strip, next: after.start } : strip
  })
  const across = Math.max(1, Math.floor(width / 132)), pitch = width / across, y = skyline.bottom() + (strips.length ? 44 : 30)
  const free = routes.others.map((keeper, i) => {
    const box = rect(left + i % across * pitch, y + Math.floor(i / across) * 78, pitch, 70)
    regions.push({ kind: 'keeper', keeper, ...box })
    return { keeper, ...box }
  })
  const end = Math.max(skyline.bottom(), ...free.map(b => b.y + b.height))
  return { routes, legend, key, strips: linked, regions, terminals, above, free, paper: { ...paper, height: Math.max(view.height, end + PAD) - above },
    height: Math.max(view.height, end + PAD, above + legend.height + PAD) }
}
