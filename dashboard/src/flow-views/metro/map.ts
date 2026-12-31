import type { Paint } from '../kit/canvas'
import { age, census, disk, flowCount, flowTitle, inView, label, portrait, rect } from '../kit/canvas-words'
import { byHour } from '../kit/day'
import { alongTrail, carriedBy, mostCarried, trafficOf, type Traffic } from '../kit/garland'
import type { Point } from '../kit/rail'
import type { Route, Stop } from '../kit/routes'
import type { Box } from '../look'
import type { SceneAsk, SceneFlow } from '../scene'
import type { MapPage, Strip } from './plan'
import { digits, freeStop, ink, lines, normal, sheet, stop, title, yellow } from './stations'

/** The least a line is wide, and how wide a hollow one is with the paper inside it. */
const THIN = 5, HOLLOW = 9, INSIDE = 4

const routeColour = (line: Route) => line.flow.on ? lines[line.flow.tint] ?? ink : '#676d6a'
function badge(p: Paint, n: number, colour: string, center: Point, radius: number) {
  disk(p.c, center.x, center.y, radius, colour)
  label(p.c, String(n), rect(center.x - radius + 2, center.y - radius, radius * 2 - 4, radius * 2), digits, radius * 1.48, '#fff', 'center')
}

function announcement(p: Paint, box: Box, ask: SceneAsk) {
  const { c } = p, { x, y, width, height } = box
  c.fillStyle = yellow
  c.beginPath()
  c.roundRect(x, y, width, height, 11)
  c.fill()
  const cy = y + height / 2
  portrait(p, ask.keeper, x + 28, cy, 21, ink, yellow)
  label(c, ask.keeper, rect(x + 56, y + 2, width - 161, 19), normal, 13, ink, 'left', 'name')
  const when = ask.askedAt === null ? '질문' : age(p.unix - ask.askedAt) + ' 전'
  label(c, ask.canAnswer ? when : '읽기 전용', rect(x + width - 99, y + 2, 88, 19), normal, 13, ink, 'right')
  label(c, ask.text, rect(x + 56, cy - 7, width - 66, 31), title, 17, ink)
}

function timetable(p: Paint, box: Box, track: Route) {
  const { c } = p, { x, y, width, height } = box
  const { flow } = track, colour = routeColour(track), first = track.number === 1
  const r = first ? 28 : 15, center = { x: x + r + 2, y: y + height / 2 }
  badge(p, track.number, colour, center, r)
  const left = center.x + r + 8, length = x + width - left - 5
  const countW = Math.min(106, length * 0.4)
  const h = first ? 32 : 20
  label(c, flowTitle(flow), rect(left, y + 2, length - countW - 4, h), title, first ? 20 : 15, ink)
  label(c, flowCount(flow), rect(x + width - countW - 5, y + 1, countW, h), digits, first ? 31 : 21, ink, 'right', 'figure')
  c.fillStyle = '#25221c24'
  c.fillRect(left, y + height - 9, length, 1)
  if (!flow.on) return
  if (flow.day === null) {
    label(c, '전달 기록 미확인', rect(left, y + h, length, height - h), normal, 12, ink)
    return
  }
  const hours = byHour(flow.day), most = height - h - 14, peak = Math.max(1, ...hours.map(n => n ?? 0)), step = length / hours.length
  for (const [i, n] of hours.entries()) {
    if (n === 0) continue
    const tall = n === null ? most : Math.max(2, most * n / peak)
    c.fillStyle = n === null ? '#bebfb7' : colour
    c.fillRect(left + i * step, y + height - 9 - tall, step * 0.6, tall)
  }
}

/** The corners of a line: level, then at 45 degrees halfway between two stops, then level again. */
export function cornersOf(stops: readonly Point[]): Point[] {
  const corners: Point[] = []
  for (const [i, to] of stops.entries()) {
    const from = stops[i - 1], dy = from ? Math.abs(to.y - from.y) : 0
    if (from && dy > 0) {
      const middle = (from.x + to.x) / 2, half = Math.sign(to.x - from.x) * dy / 2
      corners.push({ x: middle - half, y: from.y }, { x: middle + half, y: to.y })
    }
    corners.push(to)
  }
  return corners
}

/** The line in stretches, as long as each can be. A stretch shows what is known of all who are still ahead on it, also
 * of those where the line goes on below. */
export function stretchesOf({ route: { flow, stops }, start, stations, next, reverse, x, width }: Strip) {
  const stretches: { readonly traffic: Traffic; readonly corners: Point[] }[] = []
  let from = start
  const go = (way: readonly Point[], ahead: readonly Stop[]) => {
    const traffic = trafficOf(flow, ahead.map(stop => ({ stop }))), last = stretches.at(-1)
    if (last?.traffic === traffic) last.corners.push(...way)
    else stretches.push({ traffic, corners: [from, ...way] })
    from = way.at(-1) ?? from
  }
  let passed = 0
  for (const { point, stop } of stations) {
    const at = stops.indexOf(stop)
    go(cornersOf([from, point]).slice(1), stops.slice(at))
    passed = at + 1
  }
  if (next) {
    const edge = reverse ? x + 6 : x + width - 6
    go([{ x: edge, y: from.y }, { x: edge, y: next.y }, next], stops.slice(passed))
  }
  return stretches
}

/** Through all corners, each of them round. */
function trace(c: CanvasRenderingContext2D, corners: readonly Point[], radius: number) {
  const [first] = corners, last = corners.at(-1)
  if (!first || !last) return
  c.beginPath()
  c.moveTo(first.x, first.y)
  for (let i = 1; i < corners.length - 1; i++) {
    const at = corners[i], to = corners[i + 1]
    if (at && to) c.arcTo(at.x, at.y, to.x, to.y, radius)
  }
  c.lineTo(last.x, last.y)
  c.stroke()
}

/** How wide the line of each flow is. When not all of a day could be read, a line is as wide as what was, also when
 * the others are measured by it. */
export function widthsOf(flows: readonly SceneFlow[]): ReadonlyMap<string, number> {
  const most = mostCarried(flows)
  return new Map(flows.map(flow => [flow.id, THIN + 13 * Math.sqrt(carriedBy(flow) / most)]))
}

function rails(p: Paint, s: Strip, weight: number) {
  const { c } = p, { flow, number } = s.route
  const colour = routeColour(s.route)
  if (!s.stations.length) return
  const stops = [s.start, ...s.stations.map(({ point }) => point)], stretches = stretchesOf(s)
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.24
  c.lineCap = 'round'
  c.lineJoin = 'round'
  for (const [surface, more] of [[sheet, 8], [colour, 0]] as const) for (const { traffic, corners } of stretches) {
    c.setLineDash(traffic === 'broken' ? [2, 11] : [])
    c.strokeStyle = surface
    c.lineWidth = (traffic === 'full' ? weight : traffic === 'bare' ? HOLLOW : THIN) + more
    trace(c, corners, 26)
  }
  // A line that carried nothing is hollow: a thin one could also have carried a little. It is as empty while the line is
  // faint, or it would look like one that is full.
  const strength = c.globalAlpha
  c.globalAlpha = 1
  c.setLineDash([])
  c.strokeStyle = sheet
  c.lineWidth = INSIDE
  for (const { traffic, corners } of stretches) if (traffic === 'bare') trace(c, corners, 26)
  c.globalAlpha = strength
  const big = s.first && number === 1
  badge(p, number, colour, s.start, big ? 27 : 20)
  label(c, flowTitle(flow), rect(s.start.x - 60, s.start.y + (big ? 31 : 24), 120, 40), title, big ? 19 : 15, { fill: ink, outline: sheet }, 'center', 'two')
  for (const arrival of p.arriving) {
    if (arrival.flow !== flow.id) continue
    const destination = s.stations.findIndex(site => site.stop.receiver.end.key === arrival.end)
    if (destination < 0) continue
    const at = alongTrail(cornersOf(stops.slice(0, destination + 2)), p.progress)
    c.fillStyle = '#ffce16'
    c.strokeStyle = ink
    c.lineWidth = 1.6
    c.beginPath()
    c.roundRect(at.x - 16, at.y - 9, 32, 18, 5)
    c.fill()
    c.stroke()
    label(c, String(arrival.count), rect(at.x - 14, at.y - 9, 28, 18), digits, 15, ink, 'center')
  }
  c.restore()
  for (const station of s.stations) {
    const { stop: { keeper, receiver } } = station
    c.save()
    c.globalAlpha = p.light.line(flow.id, receiver.end.keepers) || (keeper && p.light.keeper(keeper.name)) ? 1 : 0.28
    stop(p, station, colour)
    c.restore()
  }
}

/** A river and its park. They stand for nothing: they give the lines a place to cross. */
function river(p: Paint, { x, y, width, height }: Box) {
  const { c } = p, bends: Point[] = [{ x: x + width * 0.78, y: y - 60 }]
  for (let i = 0; y + i * 560 < y + height; i++) {
    const near = x + width * (i % 2 ? 0.8 : 0.24), top = y + 150 + i * 560, last = bends.at(-1)
    if (!last) break
    const reach = Math.abs(near - last.x) * 0.45
    bends.push({ x: last.x, y: top - reach / 2 }, { x: near, y: top + reach / 2 })
  }
  const last = bends.at(-1)
  if (last) bends.push({ x: last.x, y: y + height + 80 })
  c.save()
  c.beginPath()
  c.rect(x - 6, y, width + 24, height)
  c.clip()
  c.lineCap = c.lineJoin = 'round'
  c.strokeStyle = '#dfe9cf'
  c.lineWidth = 118
  trace(c, bends, 150)
  c.strokeStyle = '#c4dfe9'
  c.lineWidth = 66
  trace(c, bends, 150)
  c.restore()
}

export function drawMap(p: Paint, page: MapPage) {
  const { c, scene, width, height, top } = p, { legend, routes } = page
  c.fillStyle = sheet
  c.fillRect(0, top, width, height)
  river(p, page.paper)
  c.fillStyle = '#e9ecdf'
  c.fillRect(0, top, legend.x + legend.width + 6, height)
  label(c, '촛불노선도', rect(legend.x, 8, legend.width, 39), title, 34, ink)
  label(c, census(scene), rect(legend.x, 48, legend.width, 19), normal, 14, ink)
  if (!scene.asks?.length) label(c, scene.asks === null ? '질문을 읽을 수 없습니다' : '열린 질문이 없습니다',
    rect(legend.width + 32, 10, width - legend.width - 48, 54), normal, 16, ink)
  if (!scene.flows?.length) label(c, scene.flows === null ? '흐름 미확인' : '흐름이 없습니다',
    rect(legend.x, page.above, legend.width, 40), title, 18, ink)
  for (const region of page.regions) {
    if (!inView(p, region)) continue
    if (region.kind === 'ask') announcement(p, region, region.ask)
  }
  for (const { route, box } of page.key) if (inView(p, box)) {
    c.save()
    c.globalAlpha = p.light.flow(route.flow.id) ? 1 : 0.32
    timetable(p, box, route)
    c.restore()
  }
  const widths = widthsOf(routes.lines.map(l => l.flow))
  // The faint ones first, so that none of them cuts one that is lit.
  const isLit = ({ route }: Strip) => p.light.flow(route.flow.id)
  for (const strip of [...page.strips.filter(s => !isLit(s)), ...page.strips.filter(isLit)]) {
    const bottom = Math.max(strip.y + strip.height, strip.next?.y ?? 0)
    if (inView(p, { ...strip, height: bottom - strip.y })) rails(p, strip, widths.get(strip.route.flow.id) ?? THIN)
  }
  const first = page.free[0]
  if (first) {
    label(c, scene.flows === null ? 'Keeper' : '그룹 수신과 그 밖의 Keeper', rect(first.x + 6, first.y - 32, width - first.x - 15, 30), title, 15, ink)
    for (const site of page.free) if (inView(p, site)) {
      c.save()
      c.globalAlpha = p.light.keeper(site.keeper.name) ? 1 : 0.26
      freeStop(p, site, routes.incoming.get(site.keeper.name))
      c.restore()
    }
  }
}
