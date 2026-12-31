/** Strips of coloured paper. A flow is a tag on the left, and one strip runs from it to each of its addresses.
 *
 * Every address has a row to itself. A strip bends between the tags and the first face and is level from there on, so
 * it can cross another strip and never a face or a name. A Keeper stands beside the first flow that reaches it. The
 * strips of the next flows go there as well. From further down a strip would leave the screen: it ends at a slip that
 * names the Keeper. */
import type { Layout, Region, Terminal, View } from '../kit/canvas'
import { rect } from '../kit/canvas-words'
import { carriedBy, mostCarried, strandsIn } from '../kit/garland'
import { notices, type Point } from '../kit/rail'
import { routesOf, type Route, type Routes, type Stop } from '../kit/routes'
import type { Box } from '../look'
import type { FlowScene } from '../scene'

export interface Seat extends Box {
  readonly stop: Stop
  readonly route: Route
  readonly centre: Point
  readonly radius: number
  readonly label: Box
}
export interface Strip {
  readonly stop: Stop
  readonly from: Point
  /** Where it has finished bending. */
  readonly level: Point
  readonly to: Point
  readonly port: Terminal
}
export interface Sheet {
  readonly route: Route
  /** As high as what the flow carried asks for, under the title. */
  readonly tag: Box
  readonly title: Box
  readonly strips: readonly Strip[]
}
export interface Desk extends Layout {
  readonly routes: Routes
  readonly sheets: readonly Sheet[]
  readonly seats: readonly Seat[]
  readonly edge: ReturnType<typeof strandsIn>['regions']
  readonly census: Box
  /** Where the tags begin. */
  readonly start: number
  readonly peak: number
  /** How wide the strip of the most deliveries would be. All strips have this one measure, or a strip that shares its
   * face could be narrower than one that carried less to a face of its own. */
  readonly widest: number
}

/** A row is as high as the window allows, between these two. */
const ROW = { least: 56, most: 128 }
const TITLE = 26, TAG = 72, FIRST_TAG = 96, BETWEEN = 16
const NOTE = 64, PORT = 24
/** What a row must have for each strip that ends at its face, and how much of the desk shows between two of them. */
const ABREAST = 17, APART = 4
/** The least that a strip is wide, that one takes up beside another, and that a tag is high. */
const NARROWEST = 5, LAID = 13, SHORTEST_TAG = 40
/** So many flows further down, a strip still goes to the face itself. */
const REACH = 2
/** So far down from the first of its faces a tag stands at most, or a long flow would begin below the window. */
const HANG = 150
/** How far to the right each next face stands, so that they do not form a column. */
const STAGGER = [0.62, 0, 1, 0.3, 0.8, 0.12] as const

const joins = (route: Route, stop: Stop) => stop.transfer !== null && route.number - stop.transfer <= REACH
const heightOf = (route: Route) => TITLE + (route.number === 1 ? FIRST_TAG : TAG)
/** Between the least and the most, for so much of the peak. A quarter of the peak is already half of the way. */
const grown = (least: number, most: number, carried: number, peak: number) => least + (most - least) * Math.sqrt(Math.min(1, carried / peak))

export const widthOf = ({ stop }: Strip, { widest, peak }: Pick<Desk, 'widest' | 'peak'>) => grown(NARROWEST, widest, stop.receiver.delivered ?? 0, peak)

export function deskOf(scene: FlowScene, view: View, before: Desk | null = null): Desk {
  const routes = routesOf(scene, before?.routes ?? null), { width } = view
  const pad = Math.round(Math.max(20, width * 0.034)), tagWidth = Math.round(Math.max(172, Math.min(236, width * 0.165)))
  const census = rect(pad, 18, tagWidth, NOTE)
  const left = pad + tagWidth + 28, notes = notices(scene.asks, rect(left, 18, width - left - pad, NOTE), 330, 24)
  const start = 18 + Math.max(NOTE, notes.height) + 26, peak = mostCarried(routes.lines.map(line => line.flow))

  // How many strips end at the face that a flow brought, and how high its row must be for them.
  const arrivals = new Map<string, number>()
  const nameOf = (stop: Stop) => stop.keeper?.name ?? stop.receiver.end.keepers[0] ?? ''
  for (const route of routes.lines) for (const stop of route.stops) {
    if (stop.keeper || joins(route, stop)) arrivals.set(nameOf(stop), (arrivals.get(nameOf(stop)) ?? 0) + 1)
  }
  const strandsAt = (stop: Stop) => stop.keeper ? arrivals.get(stop.keeper.name) ?? 1 : 1
  const blocks = routes.lines.map(route => ({ route, own: route.stops.filter(stop => !joins(route, stop)) }))
  const edgeAt = (y: number) => strandsIn(routes, y, pad, width - 2 * pad, 136, 64, 0)
  const free = view.height - start - (edgeAt(0).bottom ? edgeAt(0).bottom + 44 : 0) - 24
  const rowFor = (row: number, stop: Stop) => Math.max(row, strandsAt(stop) * ABREAST + 12)
  const deep = (row: number) => blocks.reduce((sum, { route, own }) =>
    sum + BETWEEN + Math.max(heightOf(route), own.reduce((all, stop) => all + rowFor(row, stop), 0)), 0)
  let row = ROW.least
  while (row < ROW.most && deep(row + 4) <= free) row += 4

  const radius = Math.min(54, row / 2 - 3), labelWidth = Math.round(Math.max(118, Math.min(168, width * 0.115)))
  const spread = width * 0.15, first = width - pad - labelWidth - 10 - radius - spread, level = first - radius - 34
  const seats: Seat[] = [], places: { readonly route: Route; readonly title: Box; readonly tag: Box }[] = []
  const homes = new Map<string, Seat>(), seatOf = new Map<Stop, Seat>()
  // What is left over goes above, so that a few flows do not hang from the top.
  let y = start + Math.max(0, Math.min(90, (free - deep(row)) / 2))
  for (const { route, own } of blocks) {
    const tall = own.reduce((sum, stop) => sum + rowFor(row, stop), 0), block = Math.max(heightOf(route), tall)
    const full = heightOf(route) - TITLE, tagTall = grown(SHORTEST_TAG, full, carriedBy(route.flow), peak)
    const tagTop = y + Math.min(HANG, (block - heightOf(route)) / 2) + TITLE + (full - tagTall) / 2
    places.push({ route, title: rect(pad, tagTop - TITLE, tagWidth, TITLE - 4), tag: rect(pad, tagTop, tagWidth, tagTall) })
    let top = y + (block - tall) / 2
    for (const stop of own) {
      const height = rowFor(row, stop), centre = { x: first + spread * (STAGGER[seats.length % STAGGER.length] ?? 0), y: top + height / 2 }
      const label = rect(centre.x + radius + 10, centre.y - Math.min(row, 72) / 2, labelWidth, Math.min(row, 72))
      const seat: Seat = { stop, route, centre, radius, label, ...rect(centre.x - radius, top, 2 * radius + 10 + labelWidth, height) }
      seats.push(seat)
      seatOf.set(stop, seat)
      if (stop.keeper) homes.set(stop.keeper.name, seat)
      top += height
    }
    y += block + BETWEEN
  }

  // At a face the strips lie in the order of their tags, and at a tag in the order of the faces: neighbours never cross.
  const met = new Map<Seat, Stop[]>()
  const drawn = places.map(place => {
    const ends = place.route.stops.flatMap(stop => {
      const seat = seatOf.get(stop) ?? homes.get(nameOf(stop))
      return seat ? [{ stop, seat }] : []
    }).sort((a, b) => a.seat.centre.y - b.seat.centre.y)
    for (const { stop, seat } of ends) met.set(seat, [...met.get(seat) ?? [], stop])
    return { ...place, ends }
  })
  // As wide as the strips can be that meet at a face: they stay in its row, and the outermost still points at it.
  const across = (stop: Stop, widest: number) => Math.max(LAID, grown(NARROWEST, widest, stop.receiver.delivered ?? 0, peak))
  const spanOf = (stops: readonly Stop[], widest: number) => stops.reduce((sum, stop) => sum + APART + across(stop, widest), -APART)
  const holds = (widest: number) => [...met].every(([seat, stops]) => {
    const span = spanOf(stops, widest)
    return span <= seat.height - 10 && [stops.slice(0, 1), stops.slice(-1)].every(outer => span - spanOf(outer, widest) <= 1.7 * radius)
  })
  let widest = Math.min(54, row * 0.6)
  while (widest > LAID && !holds(widest)) widest -= 0.5

  const sheets = drawn.map(({ route, title, tag, ends }): Sheet => {
    const middle = tag.y + tag.height / 2, step = Math.min(22, (tag.height - 14) / Math.max(1, ends.length))
    const strips = ends.map(({ stop, seat }, i): Strip => {
      const all = met.get(seat) ?? [stop], upTo = all.slice(0, all.indexOf(stop) + 1)
      const at = seat.centre.y - spanOf(all, widest) / 2 + spanOf(upTo, widest) - across(stop, widest) / 2
      const to = { x: seat.centre.x - seat.radius - 9, y: at }
      // Strips that meet share the place where a hand takes them, each as high as it lies.
      const grip = all.length > 1 ? across(stop, widest) + APART : Math.max(PORT, across(stop, widest))
      const port = { flow: route.flow, end: stop.receiver.end.key, ...rect(to.x - PORT + 3, at - grip / 2, PORT, grip) }
      return { stop, to, port, from: { x: tag.x + tag.width, y: middle + (i - (ends.length - 1) / 2) * step },
        level: { x: level, y: at } }
    })
    return { route, title, tag, strips }
  })

  const bottom = y + (sheets.length ? 28 : 40), edge = edgeAt(bottom)
  const regions: Region[] = [
    ...sheets.map(({ route, title, tag }) => ({ kind: 'flow' as const, flow: route.flow, ...rect(tag.x, title.y, tag.width, tag.y + tag.height - title.y) })),
    ...seats.map(({ stop, route, x, y: top, width: wide, height }): Region => stop.keeper
      ? { kind: 'keeper', keeper: stop.keeper, ...rect(x, top, wide, height) } : { kind: 'flow', flow: route.flow, ...rect(x, top, wide, height) }),
    ...edge.regions, ...notes.regions,
  ]
  return { routes, sheets, seats, edge: edge.regions, census, start, regions, terminals: sheets.flatMap(s => s.strips.map(strip => strip.port)),
    peak, widest, height: Math.max(view.height, edge.regions.length ? edge.bottom + 24 : y + 10) }
}
