import type { Paint } from '../kit/canvas'
import { flowCount, flowTitle, label, numberOf, rect } from '../kit/canvas-words'
import type { Card, Panel } from '../kit/panels'
import type { Point } from '../kit/rail'
import { sourceName } from '../kit/routes'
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

/** The march and the road follow the same elbow at the receiving gate. */
export function stepAt(from: Point, to: Point, advance: number): Point {
  const dx = Math.abs(to.x - from.x), dy = Math.abs(to.y - from.y)
  const d = advance * (dx + dy)
  return { x: from.x + Math.sign(to.x - from.x) * Math.min(dx, d),
    y: from.y + Math.sign(to.y - from.y) * Math.min(dy, Math.max(0, d - dx)) }
}

function march(p: Paint, start: Point, card: Card, peak: number) {
  const { c } = p, { port, stop: { receiver } } = card, { flow } = port
  const to = { x: port.x + 12, y: port.y + 12 }
  const colour = flow.on ? banner(flow.tint) : '#9a9689'
  const width = 2 + 2 * Math.round(3 * Math.sqrt((receiver.delivered ?? 0) / peak))
  const road = (size: number, surface: string) => {
    fill(c, start.x, start.y - size / 2, to.x - start.x + size / 2, size, surface)
    fill(c, to.x - size / 2, Math.min(start.y, to.y) - size / 2, size, Math.abs(start.y - to.y) + size, surface)
  }
  c.save()
  c.globalAlpha = p.light.line(flow.id, receiver.end.keepers) ? 1 : 0.32
  road(width + 4, ink)
  road(width + 2, '#ac7943')
  road(width, colour)
  if (flow.on && receiver.delivered != null && receiver.delivered > 0) {
    for (let i = start.x; i < to.x - 2; i += 10) fill(c, i, start.y - 1, 4, 2, paper)
  }
  bevel(c, to.x - 7, to.y - 7, 14, 14, flow.canChange ? ink : colour, gold)
  const arrival = p.arriving.find(a => a.flow === flow.id && a.end === receiver.end.key)
  if (arrival) {
    const count = Math.min(arrival.count, Math.floor((to.x - start.x) / 14) + 1)
    for (let i = 0; i < count; i++) {
      const point = stepAt(start, to, Math.max(0, p.progress - i / (count + 2)))
      if (card.stop.keeper) soldier(p, card.stop.keeper.name, point.x, point.y, true, true, 1)
      else fill(c, point.x - 3, point.y - 3, 6, 6, gold)
    }
  }
  c.restore()
}

function camp(p: Paint, site: Card, colour: string) {
  const { c } = p, { x, y, width, height, stop } = site
  const { keeper, receiver, transfer } = stop, left = x + 24, span = width - 30
  const line = y + height - 26, mid = left + span / 2
  if (!keeper) {
    tower(c, mid, line - 17, colour, height > 110)
    bevel(c, left, line - 17, span, 18, ink, colour)
    const name = transfer ? '↗ ' + transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '수신처'
    label(c, name + ' ' + numberOf(receiver.delivered), rect(left + 4, line - 16, span - 8, 16), regular, 12, paper, 'center', 'figure')
  } else {
    const waiting = keeper.backlog, full = height >= 151, marker = waiting !== 0
    const x0 = marker ? left + span * 0.28 : mid
    const foot = full ? y + height / 2 + 9 : line - 4
    if (full) {
      tower(c, x0 - 13, foot + 3, colour, true)
      tower(c, x0 + 14, foot + 3, colour, false)
    }
    soldier(p, keeper.name, x0, foot, keeper.activity === 'turning', false, 2)
    if (marker) {
      const start = left + span * 0.54, w = span * 0.46
      const flag = rect(start, foot - 43, w, 25)
      bevel(c, flag.x, flag.y, w, 25, waiting === null ? shade : red, gold)
      label(c, numberOf(waiting), rect(start + 4, flag.y, w - 8, 25), heavy, 21, paper, 'center', 'figure')
      const across = Math.max(1, Math.floor((span - 4) / 11))
      const rows = Math.max(0, Math.floor((line - foot - 6) / 14))
      const shown = Math.min(waiting ?? 0, across * rows)
      for (let n = 0; n < shown; n++) {
        soldier(p, keeper.name, left + 8 + n % across * 11, foot + 16 + Math.floor(n / across) * 14, false, true, 1)
      }
    }
  }
  fill(c, x + 4, line, width - 8, 19, ink)
  label(c, keeper?.name ?? receiver.end.title, rect(x + 7, line, width - 14, 19), regular, 14, paper, 'center', keeper ? 'name' : 'line')
}

export function territory(p: Paint, area: Panel, peak: number) {
  const { c } = p, { route, source, cards } = area, { flow } = route
  const { x, y, width, height } = source
  const colour = flow.on ? banner(flow.tint) : '#aca698'
  const foot = { x: x + width / 2, y: y + height / 2 }
  for (const site of cards) march(p, foot, site, peak)
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.48
  const w = Math.min(203, width - 14), start = foot.x - w / 2
  tower(c, foot.x - 20, foot.y + 18, colour, true)
  tower(c, foot.x + 20, foot.y + 18, colour, true)
  tower(c, foot.x, foot.y + 22, colour, false)
  bevel(c, start, y + 10, w, 43, colour, ink)
  label(c, flowTitle(flow), rect(start + 6, y + 13, w - 12, 37), heavy, 15, ink, 'center', 'two')
  bevel(c, start + 7, foot.y + 27, w - 14, 36, ink, colour)
  label(c, flowCount(flow), rect(start + 12, foot.y + 30, w - 24, 30), heavy, 25, gold, 'center', 'figure')
  label(c, sourceName(route), rect(start + 4, foot.y + 65, w - 8, 20), regular, 13, paper, 'center')
  c.restore()
  for (const site of cards) {
    const k = site.stop.keeper
    c.save()
    c.globalAlpha = (k ? p.light.keeper(k.name) : p.light.flow(flow.id)) ? 1 : 0.34
    camp(p, site, colour)
    c.restore()
  }
}
