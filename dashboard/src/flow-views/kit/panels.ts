/** Fit complete columns of addresses beside their source. When a fan is
 * wider than the stage the next row repeats the same source. */
import type { Box } from '../look'
import type { Region, Terminal } from './canvas'
import { rect } from './canvas-words'
import { needsQueueSpace } from './places'
import type { Route, Routes, Stop } from './routes'

interface Column { readonly width: number; readonly stops: readonly Stop[] }
interface Block {
  readonly sourceWidth: number
  readonly width: number
  readonly columns: readonly Column[]
  readonly route: Route
  readonly continued: boolean
}

export interface Card extends Box {
  readonly port: Terminal
  readonly stop: Stop
}
export interface Panel extends Box {
  readonly source: Box
  readonly cards: readonly Card[]
  readonly route: Route
  readonly continued: boolean
}
export interface Sizing {
  readonly source: (route: Route) => number
  readonly place: number
  readonly wide: number
  readonly lane: number
  readonly minHeight: number
  readonly maxHeight: number
}

function columnsFor(route: Route, size: Sizing): Column[] {
  const columns: Column[] = []
  const { stops } = route
  for (let i = 0; i < stops.length; i++) {
    const here = stops[i], next = stops[i + 1]
    if (!here) continue
    if (needsQueueSpace(here.keeper)) columns.push({ stops: [here], width: size.wide })
    else if (next && !needsQueueSpace(next.keeper)) {
      columns.push({ stops: [here, next], width: size.place })
      i++
    } else columns.push({ stops: [here], width: size.place })
  }
  return columns
}

function blocksIn(routes: Routes, width: number, size: Sizing): Block[][] {
  const rows: Block[][] = []
  let remaining = 0
  for (const route of routes.lines) {
    const columns = columnsFor(route, size)
    const sourceWidth = Math.min(size.source(route), width)
    let at = 0
    do {
      const from = at
      let span = sourceWidth
      while (at < columns.length) {
        const w = columns[at]?.width ?? 0
        if (at > from && span + w > width) break
        span += w
        at++
      }
      if (span > remaining || !rows.length) { rows.push([]); remaining = width }
      rows.at(-1)?.push({ sourceWidth, width: span, columns: columns.slice(from, at), route, continued: from > 0 })
      remaining -= span
    } while (at < columns.length)
  }
  return rows
}

export function panelsIn(routes: Routes, room: Box, size: Sizing) {
  const rows = blocksIn(routes, room.width, size)
  const height = Math.min(size.maxHeight, Math.max(size.minHeight, room.height / Math.max(1, rows.length)))
  const panels: Panel[] = [], regions: Region[] = [], terminals: Terminal[] = []
  let y = room.y
  for (const row of rows) {
    const scale = room.width / row.reduce((total, block) => total + block.width, 0)
    let x = room.x
    for (const block of row) {
      const { route, continued } = block
      const source = rect(x, y, block.sourceWidth * scale, height)
      const cards: Card[] = []
      regions.push({ ...source, kind: 'flow', flow: route.flow })
      let at = x + source.width
      for (const col of block.columns) {
        const width = col.width * scale
        const h = col.stops.length === 2 ? (height - size.lane) / 2 : height
        for (const [i, stop] of col.stops.entries()) {
          const top = y + i * (h + size.lane)
          const box = rect(at, top, width, h)
          const port = { flow: route.flow, end: stop.receiver.end.key, ...rect(at, top + (h - 24) / 2, 24, 24) }
          cards.push({ ...box, stop, port })
          terminals.push(port)
          if (stop.keeper) regions.push({ ...box, kind: 'keeper', keeper: stop.keeper })
          else regions.push({ ...box, kind: 'flow', flow: route.flow })
        }
        at += width
      }
      panels.push({ ...rect(x, y, at - x, height), source, cards, route, continued })
      x = at
    }
    y += height
  }
  return { panels, regions, terminals, bottom: y }
}

/** People without a direct line keep their own card and keyboard target. */
export function restIn(routes: Routes, top: number, left: number, width: number, minimum: number, step: number) {
  const across = Math.max(1, Math.floor(width / minimum))
  const pitch = width / across
  const regions = routes.others.map((keeper, i) => ({
    kind: 'keeper' as const, keeper, ...rect(left + i % across * pitch, top + Math.floor(i / across) * step, pitch, step),
  }))
  return { regions, bottom: top + Math.ceil(regions.length / across) * step }
}
