/** A map of addresses. Rails reserve the same space for a quiet and a busy
 * station. The route bends at the paper edge when its stations span rows. */
import type { Layout, Terminal, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { notices, type Point } from '../kit/rail'
import { routesOf, type Route, type Routes, type Stop } from '../kit/routes'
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
}

const PAD = 12, LINE = 44, LEAD = 74
const CELL = 116, SOURCE = 58, ROW = 100, BEND = 42
interface Section {
  readonly route: Route
  readonly first: boolean
  readonly last: boolean
  readonly reverse: boolean
  readonly width: number
  readonly stops: readonly Stop[]
}

/** Split only at station boundaries. A long route owns every row it crosses. */
function rowsOf(lines: readonly Route[], room: number): readonly Section[][] {
  const rows: Section[][] = []
  const capacity = Math.max(1, Math.floor((room - SOURCE) / CELL))
  for (const route of lines) {
    if (!route.stops.length) continue
    for (let i = 0; i < route.stops.length; i += capacity) {
      const stops = route.stops.slice(i, i + capacity)
      const first = i === 0, last = i + capacity >= route.stops.length
      const alone = route.number === 1 || !first || !last
      const width = alone ? room : SOURCE + stops.length * CELL
      const section = { route, first, last, width, stops, reverse: i / capacity % 2 === 1 }
      const row = rows.at(-1)
      if (row && row.reduce((total, part) => total + part.width, 0) + width <= room) row.push(section)
      else rows.push([section])
    }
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
  const rows = rowsOf(routes.lines, width)
  const across = Math.max(1, Math.floor(width / CELL))
  const lastRows = Math.ceil(routes.others.length / across)
  const otherSpace = lastRows ? lastRows * 68 + 30 : 0
  const base = rows.length && rows[0]?.[0]?.route.number === 1 ? BEND : 0
  const step = Math.max(ROW, Math.min(150, (view.height - PAD - above - otherSpace - base) / Math.max(rows.length, 1)))
  const chartH = base + rows.length * step + otherSpace
  const listH = Math.max(chartH, view.height - above - PAD)
  const lineH = Math.max(34, Math.min(LINE + 9, (listH - LEAD) / Math.max(1, routes.lines.length - 1)))
  const legend = rect(PAD, above, legendW, routes.lines.length ? LEAD + lineH * (routes.lines.length - 1) : 0)
  const key = routes.lines.map((route, i) => {
    const y = i === 0 ? above : above + LEAD + (i - 1) * lineH
    const box = rect(PAD, y, legendW, i === 0 ? LEAD : lineH)
    regions.push({ kind: 'flow', flow: route.flow, ...box })
    return { box, route }
  })

  const strips: Strip[] = []
  let y = above
  for (const [index, row] of rows.entries()) {
    const h = step + (index === 0 ? base : 0)
    const total = row.reduce((n, line) => n + line.width, 0)
    let x = left
    for (const part of row) {
      const { route, first, last, reverse, stops } = part
      const long = first && route.number === 1
      const column = width * part.width / total
      const label = long ? Math.max(SOURCE, Math.min(207, column - stops.length * CELL)) : SOURCE
      const cell = (column - label) / stops.length
      const bx = (d: number) => x + (reverse ? column - d : d)
      const start = { x: bx(29), y: y + (long ? 30 : h * 0.4) }
      const stations = stops.map((stop, i): Station => {
        const sx = bx(label + (i + 0.5) * cell)
        const top = y + (long ? BEND * (i + 1) / stops.length : 0)
        const span = Math.min(cell, 270)
        const box = rect(sx - span / 2, top, span, step)
        const point = { x: sx, y: top + step * 0.4 }
        const port = { flow: route.flow, end: stop.receiver.end.key,
          ...rect(reverse ? box.x + span - 24 : box.x, point.y - 12, 24, 24) }
        terminals.push(port)
        if (stop.keeper) regions.push({ kind: 'keeper', keeper: stop.keeper, ...box })
        else regions.push({ kind: 'flow', flow: route.flow, ...box })
        return { box, point, port, stop }
      })
      regions.push({ kind: 'flow', flow: route.flow, ...rect(reverse ? x + column - label : x, y, label, h) })
      strips.push({ x, y, width: column, height: h, route, first, last, reverse, start, stations })
      x += column
    }
    y += h
  }
  const free = routes.others.map((keeper, i) => {
    const pitch = width / across
    const box = rect(left + i % across * pitch, y + 30 + Math.floor(i / across) * 68, pitch, 68)
    regions.push({ kind: 'keeper', keeper, ...box })
    return { keeper, ...box }
  })
  return { routes, legend, key, strips, regions, terminals, above, free, height: Math.max(view.height, above + chartH + PAD, above + legend.height + PAD) }
}
