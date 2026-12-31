import type { Paint } from '../kit/canvas'
import { flowCount, flowTitle, label, numberOf, rect } from '../kit/canvas-words'
import { alongTrail, carriedBy, limbsOf, trafficOf, trailTo, type Garland, type Hanging } from '../kit/garland'
import type { Point } from '../kit/rail'
import { sourceName } from '../kit/routes'
import { stepsAlong } from '../kit/trails'
import { isGone } from '../scene'
import { banner, bevel, fill, gold, heavy, ink, paper, red, regular, shade, soldier, type Pen } from './tiles'

function tower(c: Pen, x: number, y: number, roof: string, pennant: boolean) {
  fill(c, x - 11, y - 29, 23, 30, ink)
  fill(c, x - 10, y - 28, 20, 27, '#bb8562')
  for (let i = 0; i < 5; i++) {
    fill(c, x - 10, y - 4 - i * 4, 20, 1, '#764d4a')
    fill(c, x - 7 + i % 2 * 4, y - 7 - i * 4, 1, 4, '#764d4a')
  }
  fill(c, x - 3, y - 9, 7, 10, ink)
  fill(c, x - 1, y - 7, 3, 7, shade)
  for (const dx of [-6, 0, 6]) fill(c, x + dx - 1, y - 24, 3, 5, ink)
  for (let n = 0; n < 7; n++) {
    const d = 14 - n
    fill(c, x - d - 1, y - 27 - n * 2, 2 * d + 3, 2, ink)
    fill(c, x - d, y - 27 - n * 2, d * 2, 1, roof)
  }
  fill(c, x - 17, y - 28, 7, 2, gold)
  fill(c, x + 11, y - 28, 7, 2, gold)
  if (pennant) {
    fill(c, x - 1, y - 58, 2, 18, ink)
    fill(c, x + 1, y - 57, 16, 9, ink)
    fill(c, x + 1, y - 56, 14, 7, roof)
    fill(c, x + 2, y - 55, 6, 4, paper)
  }
}

/** Several towers with a wall between them. More towers stand where more has been delivered. */
function castle(c: Pen, { x, y }: Point, towers: number, step: 1 | 2, roof: string) {
  c.save()
  c.translate(Math.round(x), Math.round(y))
  c.scale(step, step)
  const reach = 17 * (towers - 1) / 2
  if (towers > 1) {
    fill(c, -reach, -20, 2 * reach, 21, ink)
    fill(c, -reach, -18, 2 * reach, 18, '#93604f')
    for (let i = -reach; i < reach; i += 6) fill(c, i, -22, 3, 3, '#93604f')
  }
  // From the outside in, so that the gate stands in front.
  for (let i = 0; i < towers; i++) {
    const k = i % 2 ? towers - 1 - (i - 1) / 2 : i / 2
    tower(c, k * 17 - reach, 0, roof, i < 2)
  }
  c.restore()
}

/** Words on a strip that is only as long as they are. */
function strip(c: Pen, text: string, middle: number, y: number, most: number, mode: 'line' | 'name' = 'line') {
  c.font = regular(14)
  const width = Math.min(most, Math.ceil(c.measureText(text).width) + 14)
  fill(c, middle - width / 2, y, width, 19, ink)
  label(c, text, rect(middle - width / 2 + 5, y, width - 10, 19), regular, 14, paper, 'center', mode)
}

/** Where who receives stands: beside the road, with room for a flag and a queue on the far side. */
function seatOf({ stop: { keeper }, port, width, large }: Hanging, heading: 1 | -1) {
  const middle = (width - 2) / 2
  return port.x + 12 + heading * (large ? 52 : middle - 12 - (keeper && keeper.backlog !== 0 ? 20 : 0))
}

/** Paved roads of one flow. All edges come before all pavements, so that a fork has no seam. */
function roads(p: Paint, area: Garland, peak: number) {
  const { c } = p, { flow } = area.route, limbs = limbsOf(area)
  const colour = flow.on ? banner(flow.tint) : '#9a9689'
  const lit = ({ stop }: Hanging) => p.light.line(flow.id, stop.receiver.end.keepers)
  const wide = (n: number) => 2 + 2 * Math.round(3 * Math.sqrt(Math.min(1, n / peak)))
  const parts = limbs.flatMap(({ place, stem, ahead, branch }) => [
    { way: stepsAlong(stem, 4), traffic: trafficOf(flow, ahead), bright: ahead.some(lit), size: wide(ahead.reduce((n, { stop }) => n + (stop.receiver.delivered ?? 0), 0)) },
    { way: stepsAlong([...branch, { x: seatOf(place, area.heading), y: place.centre.y }], 4), traffic: trafficOf(flow, [place]), bright: lit(place), size: wide(place.stop.receiver.delivered ?? 0) },
  ])
  c.save()
  for (const [more, surface] of [[6, ink], [4, '#ac7943'], [0, colour]] as const) for (const { way, traffic, bright, size } of parts) {
    c.globalAlpha = bright ? 1 : 0.32
    const s = size + more
    // A road that nobody could read is washed away in places.
    for (const [i, { x, y }] of way.entries()) if (traffic !== 'broken' || i % 8 < 4) fill(c, 2 * Math.round((x - s / 2) / 2), 2 * Math.round((y - s / 2) / 2), s, s, surface)
  }
  // Footprints, where somebody came.
  for (const { way, traffic, bright } of parts) if (traffic === 'full') {
    c.globalAlpha = bright ? 1 : 0.32
    for (let i = 2; i < way.length; i += 5) { const at = way[i]; if (at) fill(c, at.x - 1, at.y - 1, 2, 2, paper) }
  }
  for (const { place } of limbs) {
    const { port, stop } = place, x = port.x + 12, y = port.y + 12
    c.globalAlpha = lit(place) ? 1 : 0.32
    bevel(c, x - 7, y - 7, 14, 14, flow.canChange ? ink : colour, gold)
    const arrival = p.arriving.find(a => a.flow === flow.id && a.end === stop.receiver.end.key)
    if (!arrival) continue
    const way = trailTo(area, place), count = Math.min(arrival.count, 5)
    for (let i = 0; i < count; i++) {
      const at = alongTrail(way, Math.max(0, p.progress - i / (count + 2)))
      if (stop.keeper) soldier(p, stop.keeper.name, at.x, at.y, true, true, 1)
      else fill(c, at.x - 3, at.y - 3, 6, 6, gold)
    }
  }
  c.restore()
}

function camp(p: Paint, site: Hanging, heading: 1 | -1, colour: string) {
  const { c } = p, { x, y, width, height, stop, port, centre } = site
  const { keeper, receiver, transfer } = stop
  // The road runs along one side. All the rest stands on the other.
  const left = heading === 1 ? port.x + 26 : x, room = width - 28, middle = left + room / 2, foot = centre.y
  if (!keeper) {
    tower(c, middle, foot - 14, colour, true)
    const name = transfer ? '↗ ' + transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '수신처'
    bevel(c, middle - 46, foot - 9, 92, 20, ink, colour)
    label(c, name + ' ' + numberOf(receiver.delivered), rect(middle - 41, foot - 7, 82, 16), regular, 12, paper, 'center', 'figure')
    strip(c, receiver.end.title, middle, y + height - 20, room)
    return
  }
  const waiting = keeper.backlog, wide = site.large, seat = seatOf(site, heading)
  if (wide || keeper.activity === 'turning') castle(c, { x: seat, y: foot + 2 }, 2, 1, colour)
  soldier(p, keeper.name, seat, foot, keeper.activity === 'turning', false, 2)
  if (waiting !== 0) {
    const w = wide ? 70 : 40, flag = seat + heading * (wide ? 72 : 44) - w / 2
    fill(c, flag - 3, foot - 46, 3, 48, ink)
    bevel(c, flag, foot - 45, w, wide ? 32 : 25, waiting === null ? shade : red, gold)
    label(c, numberOf(waiting), rect(flag + 4, foot - 44, w - 8, wide ? 30 : 24), heavy, wide ? 28 : 19, paper, 'center', 'figure')
  }
  if (wide) {
    // Those who wait march in two loose files.
    const files = Math.floor((room - 10) / 17), shown = Math.min(waiting ?? 0, 2 * files - 1)
    for (let n = 0; n < shown; n++) soldier(p, keeper.name, left + 9 + (n % files) * 17 + (n < files ? 0 : 8), foot + 19 + (n < files ? 0 : 17), false, true, 1)
  }
  strip(c, keeper.name, middle, y + height - 20, room, 'name')
}

export function territory(p: Paint, area: Garland, peak: number) {
  const { c } = p, { route, source, places, heart, heading, continued } = area, { flow } = route
  const colour = flow.on ? banner(flow.tint) : '#aca698'
  roads(p, area, peak)
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.48
  if (continued) {
    castle(c, { x: heart.x, y: heart.y + 6 }, 1, 1, colour)
    strip(c, flowTitle(flow), heart.x, heart.y + 9, source.width)
  } else {
    const step = route.number === 1 ? 2 : 1, foot = { x: heart.x, y: heart.y + 8 }
    castle(c, foot, 2 + Math.round(3 * Math.sqrt(carriedBy(flow) / peak)), step, colour)
    const w = Math.min(200, source.width - 8)
    bevel(c, heart.x - w / 2, source.y, w, 44, colour, ink)
    label(c, flowTitle(flow), rect(heart.x - w / 2 + 6, source.y + 2, w - 12, 40), heavy, 16, ink, 'center', 'two')
    c.font = heavy(step === 2 ? 30 : 24)
    const span = Math.min(source.width - 8, c.measureText(flowCount(flow)).width + 26), top = foot.y + 5
    bevel(c, heart.x - span / 2, top, span, 34, ink, colour)
    label(c, flowCount(flow), rect(heart.x - span / 2 + 5, top + 2, span - 10, 31), heavy, step === 2 ? 30 : 24, gold, 'center', 'figure')
    label(c, sourceName(route), rect(source.x, top + 34, source.width, 19), regular, 13, { fill: paper, outline: ink }, 'center')
  }
  c.restore()
  for (const site of places) {
    const k = site.stop.keeper
    c.save()
    c.globalAlpha = (k ? p.light.keeper(k.name) : p.light.flow(flow.id)) ? 1 : 0.34
    camp(p, site, heading, colour)
    c.restore()
  }
}
