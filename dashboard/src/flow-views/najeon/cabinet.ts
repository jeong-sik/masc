import type { Box } from '../look'
import type { Paint } from '../kit/canvas'
import { activity, census, dim, disk, flowCount, flowTitle, inView, label, numberOf, portrait, rect } from '../kit/canvas-words'
import type { Card, Panel } from '../kit/panels'
import { bend, between, type Point } from '../kit/rail'
import { isGone, isPresent, type SceneAsk, type SceneKeeper } from '../scene'
import { crown, type Inlay } from './plan'
import { type blossoms, fine, gilt, ivory, leaf, mother, pearl, sign } from './shell'

type Pen = CanvasRenderingContext2D
type Flowers = ReturnType<typeof blossoms>
const night = '#110d18', clay = '#6b3e32', opal = '#edb9ca'
const inlaid = (fill: string) => ({ fill, outline: night })

function drawer(c: Pen, box: Box) {
  const { x, y, width, height } = box
  const g = c.createLinearGradient(x, y, x, y + height)
  for (const [at, tone] of [[0, '#9b6242'], [0.07, '#52211f'], [0.2, '#2e1720'], [0.88, '#1b1016'], [1, '#411c24']] as const) g.addColorStop(at, tone)
  c.fillStyle = g
  c.fillRect(x, y, width, height)
  c.strokeStyle = '#a47b54'
  c.strokeRect(x + 4, y + 4, width - 8, height - 8)
  for (const sx of [1, -1]) for (const sy of [1, -1]) {
    c.save()
    c.translate(x + (sx < 0 ? width : 0), y + (sy < 0 ? height : 0))
    c.scale(sx, sy)
    c.fillStyle = gilt
    c.fillRect(2, 2, 15, 5)
    c.fillRect(2, 2, 5, 15)
    pearl(c, 9, 9, 3, gilt)
    c.restore()
  }
}

function question(p: Paint, ask: SceneAsk, box: Box) {
  const { c } = p, { x, y, width, height } = box
  drawer(c, box)
  disk(c, x + 44, y + height / 2, 26, gilt)
  portrait(p, ask.keeper, x + 44, y + height / 2, 24, night, gilt)
  const name = ask.keeper + (ask.canAnswer ? '' : ' · 읽기 전용')
  label(c, name, rect(x + 83, y + 9, width - 115, 18), fine, 13, gilt)
  label(c, ask.text, rect(x + 83, y + 27, width - 110, height - 37), sign, 17, ivory, 'left', 'two')
}

function vine(p: Paint, start: Point, card: Card, peak: number) {
  const { c } = p, { port, stop } = card
  const { receiver } = stop, { flow } = port, arrived = receiver.delivered
  const end = { x: port.x + 12, y: port.y + 12 }
  const on = flow.on && arrived !== null, hue = mother(flow.tint)
  const layers = on ? 1 + Math.round(8 * Math.sqrt(arrived / peak)) : 1
  const gold = c.createLinearGradient(start.x, 0, end.x, 0)
  gold.addColorStop(0, hue)
  gold.addColorStop(0.4, '#ffd29d')
  gold.addColorStop(0.73, hue)
  gold.addColorStop(1, '#b79254')
  c.save()
  c.globalAlpha = p.light.line(flow.id, receiver.end.keepers) ? 1 : 0.24
  c.lineWidth = 1.2
  if (!on || arrived === 0) c.setLineDash([2, 4])
  for (let i = 0; i < layers; i++) {
    const d = (i - (layers - 1) / 2) * 2
    c.beginPath()
    c.moveTo(start.x, start.y + d)
    bend(c, { x: start.x, y: start.y + d }, { x: end.x, y: end.y + d * 0.7 })
    c.strokeStyle = on ? gold : '#a69383'
    c.stroke()
  }
  c.setLineDash([])
  if (on) {
    const n = Math.floor((end.x - start.x) / 24)
    for (let i = 1; i < n; i++) {
      const point = between(start, end, i / n), dir = i % 2 === 0 ? -1 : 1
      leaf(c, point.x, point.y + dir * (layers + 1), dir * 0.94, 10 + layers / 2, hue)
    }
  }
  if (p.arriving.some(a => a.flow === flow.id && a.end === receiver.end.key)) {
    const point = between(start, end, p.progress)
    pearl(c, point.x, point.y, 5, ivory)
  }
  c.restore()
}

/** Vines to later columns also pass the nearer sockets. Keep their centres clear. */
function socket(p: Paint, { port, stop }: Card) {
  const x = port.x + 12, y = port.y + 12, { flow } = port, { c } = p
  c.save()
  c.globalAlpha = p.light.line(flow.id, stop.receiver.end.keepers) ? 1 : 0.24
  disk(c, x, y, 9, night)
  disk(c, x, y, 7, gilt)
  disk(c, x, y, 5, night)
  if (flow.canChange) pearl(c, x, y, 3, mother(flow.tint))
  c.restore()
}

function medallion(p: Paint, k: SceneKeeper, x: number, y: number, r: number, head: number) {
  const { c } = p
  const h = crown(k, p.unix, head)
  c.save()
  const ring = c.createLinearGradient(x - r, y - r, x + r, y + r)
  ring.addColorStop(0, ivory)
  ring.addColorStop(0.3, '#bd794c')
  ring.addColorStop(0.72, '#eed38e')
  ring.addColorStop(1, '#9c664f')
  if (h) {
    for (let i = -3; i <= 3; i++) {
      c.save()
      c.translate(x, y)
      c.rotate(i * 0.258)
      c.beginPath()
      c.moveTo(-r * 0.17, -r + 2)
      c.bezierCurveTo(-0.25 * r, -r - h * 0.5, 0, -r - h * 0.63, 0, -r - h * (1 - Math.abs(i) / 8))
      c.quadraticCurveTo(r * 0.3, -r - h * 0.39, r * 0.13, -r + 2)
      c.fillStyle = i % 2 ? '#f6b850' : '#ffdd8c'
      c.fill()
      c.restore()
    }
  }
  if (!isPresent(k)) c.globalAlpha *= 0.65
  disk(c, x, y, r + 2, night)
  disk(c, x, y, r, ring)
  disk(c, x, y, r - 1.7, night)
  portrait(p, k.name, x, y, r - 4, '#301d28', ivory)
  if (k.backlog) {
    const n = Math.min(k.backlog, Math.floor(r * Math.PI / 4))
    for (let i = 0; i < n; i++) {
      const a = -Math.PI * 0.5 + (i + 0.5) * Math.PI / n
      pearl(c, x + Math.cos(a) * (r + 5), y + Math.sin(a) * (r + 5), 2.85, opal)
    }
  }
  c.restore()
}

function pendant(p: Paint, card: Card) {
  const { x, y, width, height, stop } = card, { keeper, receiver } = stop, { c } = p
  const left = x + 24, available = width - 30
  const centre = left + available / 2
  const base = y + height - 21
  if (!keeper) {
    const cy = y + (height - 32) / 2
    const r = Math.min(23, (height - 46) * 0.5)
    disk(c, centre, cy, r, gilt)
    disk(c, centre, cy, r - 1.4, night)
    const what = stop.transfer ? '↗' + stop.transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '선'
    label(c, what, rect(centre - r + 1, cy - 10, 2 * r - 2, 20), sign, 13, ivory, 'center')
    label(c, receiver.end.title, rect(x + 5, base - 17, width - 10, 17), fine, 13, inlaid(ivory), 'center')
    label(c, numberOf(receiver.delivered) + '건', rect(x + 6, base, width - 12, 17), fine, 13, inlaid(gilt), 'center', 'figure')
    return
  }
  const large = height > 134, extra = large ? 18 : 0
  const head = keeper.activity === 'turning' ? Math.min(27, height * 0.15) : 0
  const counted = keeper.backlog !== 0
  const r = Math.min(52, (height - 33 - head - extra) / 2, available * (counted ? 0.258 : 0.4))
  const cx = counted ? left + r : centre
  const cy = y + (height - 23 + head - extra) / 2
  medallion(p, keeper, cx, cy, r, head)
  if (counted) {
    const start = cx + r + 10
    label(c, numberOf(keeper.backlog), rect(start, cy - r, x + width - start - 4, r * 2), sign, 42, inlaid(opal), 'center', 'figure')
  }
  if (large) label(c, activity(keeper, p.unix), rect(left, base - 20, available, 18), fine, 13, inlaid(gilt), 'center')
  label(c, keeper.name, rect(x + 6, base, width - 12, 19), fine, 14, inlaid(ivory), 'center', 'name')
}

function branch(p: Paint, panel: Panel, flowers: Flowers, max: number, light: number) {
  const { source, route, cards } = panel, { x, y, width, height } = source
  const { flow } = route, { c } = p
  const radius = Math.min(106, (height - 68) / 2, width / 2 - 8)
  const r = radius * (0.62 + 0.38 * Math.sqrt((flow.delivered ?? 0) / max))
  const center = { x: x + width / 2, y: y + height / 2 - 2 }
  for (const card of cards) vine(p, center, card, max)
  for (const card of cards) socket(p, card)
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.31
  if (!flow.on) c.globalAlpha *= 0.62
  flowers(c, center.x, center.y, r, flow.tint, light)
  label(c, flowTitle(flow), rect(x + 3, y + 3, width - 6, 30), sign, 16, ivory, 'center', 'two')
  label(c, flowCount(flow), rect(x + 6, y + height - 37, width - 12, 34), sign, 29, mother(flow.tint), 'center', 'figure')
  c.restore()
  for (const card of cards) {
    const k = card.stop.keeper
    c.save()
    c.globalAlpha = (k ? p.light.keeper(k.name) : p.light.flow(flow.id)) ? 1 : 0.33
    pendant(p, card)
    c.restore()
  }
}

export function cabinet(p: Paint, layout: Inlay, flowers: Flowers) {
  const { c, top, width, height, scene } = p
  const at = p.at && !p.stage.still.value ? p.at : null
  const shine = at ? (at.x / width - 0.5) * 2 : -0.32
  const light = c.createRadialGradient(width * 0.43 + shine * width * 0.17, top + (at?.y ?? height * 0.25), 0, width * 0.5, top + height / 2, width * 0.76)
  light.addColorStop(0, '#361c2a')
  light.addColorStop(0.6, '#17101b')
  light.addColorStop(1, '#090a12')
  c.fillStyle = light
  c.fillRect(0, top, width, height)
  c.lineWidth = 1
  c.fillStyle = clay
  c.fillRect(0, 40, width, 2)
  label(c, '촛불 자개장', rect(22, 4, 245, 33), sign, 22, gilt)
  label(c, census(scene), rect(width - 329, 6, 307, 28), fine, 16, ivory, 'right')
  if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다',
    rect(262, 6, width - 540, 28), fine, 15, gilt, 'center')
  if (!layout.panels.length) label(c, scene.flows === null ? '흐름 미확인' : '흐름이 없습니다',
    rect(10, layout.start + 10, width - 20, 43), sign, 24, ivory, 'center')
  for (const panel of layout.panels) if (inView(p, panel)) branch(p, panel, flowers, layout.peak, shine)
  for (const r of layout.edge) if (inView(p, r)) {
    const x = r.x + r.width / 2
    c.save()
    dim(p, r, 0.34)
    medallion(p, r.keeper, x, r.y + 23, 14, 7)
    if (r.keeper.backlog !== 0) label(c, numberOf(r.keeper.backlog), rect(x + 21, r.y + 7, r.width / 2 - 24, 24), fine, 14, opal, 'left', 'figure')
    label(c, r.keeper.name, rect(r.x + 3, r.y + 39, r.width - 6, 17), fine, 12, ivory, 'center', 'name')
    c.restore()
  }
  for (const r of layout.regions) if (r.kind === 'ask' && inView(p, r)) {
    c.save()
    dim(p, r, 0.51)
    question(p, r.ask, r)
    c.restore()
  }
}
