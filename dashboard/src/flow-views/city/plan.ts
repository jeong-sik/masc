/** Each road starts at its source and serves the actual address list.
 * Extend it in bounded blocks, reserving a visible depot on every row. */
import type { Layout, Region, Terminal, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { notices, type Point } from '../kit/rail'
import { routesOf, type Route, type Routes, type Stop } from '../kit/routes'
import type { Box } from '../look'
import { directKeeper, type FlowScene, type SceneEnd, type SceneKeeper } from '../scene'

/** Only a single personal source can put its face on the depot. */
export function depotFor(sources: readonly SceneEnd[]) {
  const source = sources.length === 1 ? sources[0] : undefined
  if (source?.kind === 'other') return { kind: 'antenna' } as const
  const name = source && directKeeper(source)
  return name === undefined ? { kind: 'building' } as const : { kind: 'portrait', name } as const
}

export interface Plot extends Box { readonly foot: Point }
export interface Destination extends Plot { readonly stop: Stop; readonly port: Terminal }
export interface Avenue {
  readonly depot: Plot
  readonly route: Route
  readonly homes: readonly Destination[]
}
export interface Resident extends Plot { readonly keeper: SceneKeeper }
export interface District extends Layout {
  readonly routes: Routes
  readonly streets: readonly Avenue[]
  readonly edge: readonly Resident[]
  readonly peak: number
  readonly sign: number
}

const LOT = 125, RISE = 18, LANE = 154, PAD = 11
interface Run { readonly route: Route; readonly stops: readonly Stop[] }

function streetsOf(lines: readonly Route[], columns: number) {
  const rows: Run[][] = []
  let spare = 0
  for (const route of lines) {
    const capacity = columns - 1
    for (let i = 0; i < Math.max(1, route.stops.length); i += capacity) {
      const stops = route.stops.slice(i, i + capacity)
      if (spare < stops.length + 1) { spare = columns; rows.push([]) }
      rows.at(-1)?.push({ route, stops })
      spare -= 1 + stops.length
    }
  }
  return rows
}

export function districtOf(scene: FlowScene, view: View, previous: District | null = null): District {
  const routes = routesOf(scene, previous?.routes ?? null)
  const span = view.width - 2 * PAD
  const asks = notices(scene.asks, rect(PAD, PAD, span - 204, 65), 359, 7)
  const sign = 2 * PAD + Math.max(65, asks.height)
  const columns = Math.max(2, Math.floor(span / LOT)), streets: Avenue[] = []
  const rows = streetsOf(routes.lines, columns)
  const total = rows.length + Math.ceil(routes.others.length / columns)
  const step = Math.min(236, Math.max(LANE, (view.height - sign - PAD) / Math.max(1, total)))
  const empty = rows.length === 0 ? 57 : 0
  const regions = [...asks.regions], terminals: Terminal[] = []
  const plot = (row: number, col: number, count: number): Plot => {
    const w = span / count, x = PAD + col * w
    const y = sign + empty + row * step + (col + row) % 2 * RISE
    const h = step - RISE
    return { ...rect(x, y, w, h), foot: { x: x + w / 2, y: y + h - 39 } }
  }

  for (const [row, runs] of rows.entries()) {
    let col = 0
    const n = runs.reduce((sum, run) => sum + run.stops.length + 1, 0)
    for (const { route, stops } of runs) {
      const depot = plot(row, col++, n), { flow } = route
      regions.push({ kind: 'flow', flow, ...depot })
      const homes = stops.map(stop => {
        const lot = plot(row, col++, n)
        const port = { ...rect(lot.foot.x - 54, lot.foot.y - 12, 24, 24), flow, end: stop.receiver.end.key }
        terminals.push(port)
        const place: Region = stop.keeper
          ? { kind: 'keeper', keeper: stop.keeper, ...lot }
          : { kind: 'flow', flow, ...lot }
        regions.push(place)
        return { ...lot, stop, port }
      })
      streets.push({ route, depot, homes })
    }
  }
  const edge = routes.others.map((keeper, i) => {
    const row = Math.floor(i / columns), n = Math.min(columns, routes.others.length - row * columns)
    const home = plot(row + rows.length, i % columns, n)
    regions.push({ kind: 'keeper', keeper, ...home })
    return { keeper, ...home }
  })
  const peak = Math.max(1, ...routes.lines.map(l => l.flow.delivered ?? 0))
  return { routes, streets, peak, sign, edge, regions, terminals, height: Math.max(view.height, sign + empty + total * step + PAD) }
}
