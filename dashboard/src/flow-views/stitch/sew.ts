import { flowCount, flowTitle, activity, census, disk, inView, label, numberOf, rect } from '../kit/canvas-words'
import type { Paint } from '../kit/canvas'
import type { Card, Panel } from '../kit/panels'
import { bend, between, type Point } from '../kit/rail'
import { sourceName } from '../kit/routes'
import type { Box } from '../look'
import { isPresent, type SceneAsk } from '../scene'
import { button, cotton, felt, floss, ivory, navy, numberPatch, plain, type Cloth } from './materials'
import type { Quilt } from './plan'

type Pen = CanvasRenderingContext2D

function ribbon(c: Pen, box: Box) {
  const { x, y, width, height } = box
  c.save()
  c.fillStyle = '#240f2287'
  c.fillRect(x + 3, y + 5, width, height)
  c.fillStyle = ivory
  c.fillRect(x, y, width, height)
  c.setLineDash([3, 2])
  c.lineWidth = 1.4
  c.strokeStyle = '#a5493e'
  c.strokeRect(x + 4, y + 4, width - 8, height - 8)
  c.restore()
}

function top(p: Paint, box: Box, ask: SceneAsk, cloth: Cloth) {
  const { c } = p
  ribbon(c, box)
  cloth.hoop(p, ask.keeper, box.x + 37, box.y + box.height / 2, 25, true)
  label(c, ask.keeper + (ask.canAnswer ? '' : ' · 읽기 전용'), rect(box.x + 71, box.y + 6, box.width - 84, 18), plain, 13, '#7b2a39')
  label(c, ask.text, rect(box.x + 71, box.y + 23, box.width - 84, box.height - 30), plain, 17, navy, 'left', 'two')
}

function spool(p: Paint, panel: Panel) {
  const { c } = p, { flow } = panel.route
  const { x, y, width, height } = panel.source
  const w = Math.min(230, width - 20), left = x + (width - w) / 2
  const h = Math.min(164, height - 91), top = y + (height - h) / 2
  const dye = flow.on ? floss[flow.tint] ?? ivory : '#b4a396'
  label(c, flowTitle(flow), rect(x + 10, y + 8, width - 20, top - y - 12), plain, 17, ivory, 'center', 'two')
  const thread = c.createLinearGradient(left, 0, left + w, 0)
  thread.addColorStop(0, '#271628bb')
  thread.addColorStop(0.3, '#fff1ce21')
  thread.addColorStop(0.7, '#2e113045')
  thread.addColorStop(1, '#200f2ab7')
  c.fillStyle = dye
  c.fillRect(left + 7, top, w - 14, h)
  c.fillStyle = thread
  c.fillRect(left + 7, top, w - 14, h)
  for (let i = 1; i < h - 2; i += 2) {
    c.fillStyle = '#1a041950'
    c.fillRect(left + 7, top + i, w - 14, 0.6)
    c.fillStyle = '#ffebc846'
    c.fillRect(left + 7, top + i + 0.8, w - 14, 0.7)
  }
  for (const end of [top, top + h]) {
    const wood = c.createLinearGradient(0, end - 5, 0, end + 6)
    wood.addColorStop(0, '#55311b')
    wood.addColorStop(0.25, '#ffcd7c')
    wood.addColorStop(0.63, '#a9692e')
    wood.addColorStop(1, '#421914')
    c.fillStyle = wood
    c.beginPath()
    c.roundRect(left, end - 6, w, 12, 5)
    c.fill()
  }
  numberPatch(c, flowCount(flow), rect(left + 9, top + 8, w - 18, h - 14), ivory)
  label(c, sourceName(panel.route), rect(x + 8, top + h + 10, width - 16, (height - h) / 2 - 18), plain, 13, ivory, 'center')
}

function twist(p: Paint, a: Point, b: Point, card: Card, peak: number) {
  const { c } = p, { flow } = card.port, { receiver } = card.stop
  const dye = flow.on ? floss[flow.tint] ?? ivory : '#a897a7'
  const w = 2.3 + Math.sqrt((receiver.delivered ?? 0) / peak) * 7.8
  c.save()
  c.lineCap = 'round'
  if (!flow.on || receiver.delivered === null) c.setLineDash([2, 6])
  c.beginPath()
  c.moveTo(a.x, a.y)
  bend(c, a, b)
  c.strokeStyle = '#2e071bc4'
  c.lineWidth = w + 2
  c.stroke()
  c.strokeStyle = dye
  c.lineWidth = w
  c.stroke()
  if (flow.on && receiver.delivered !== null) {
    c.setLineDash([1, 4])
    c.lineWidth = w * 0.61
    c.strokeStyle = '#fff2cc88'
    c.stroke()
  }
  c.restore()
  if (p.arriving.some(v => v.flow === flow.id && v.end === receiver.end.key)) {
    const point = between(a, b, p.progress)
    disk(c, point.x, point.y, 5, ivory)
  }
  if (receiver.waiting && receiver.waiting.count > 0) {
    const point = between(a, b, 0.77)
    button(c, point.x, point.y, 7, receiver.waiting.takenBy?.length ? '#478c81' : '#ee5543')
  }
  disk(c, b.x, b.y, 6, navy)
  disk(c, b.x, b.y, 4, dye)
  if (flow.canChange) disk(c, b.x, b.y, 2, navy)
}

function patch(p: Paint, card: Card, cloth: Cloth) {
  const { c } = p, { x, y, width, height, stop: { keeper, receiver } } = card
  const left = x + 24, room = width - 30, mid = y + height / 2
  if (!keeper) {
    button(c, left + room / 2, mid - 17, Math.min(24, height * 0.19), '#f2a248')
    label(c, receiver.end.title, rect(left, mid + 2, room, 18), plain, 15, ivory, 'center')
    label(c, numberOf(receiver.delivered) + '건', rect(left, mid + 20, room, 17), plain, 13, ivory, 'center', 'figure')
    return
  }
  const waiting = keeper.backlog, counted = waiting !== 0
  const r = Math.min(65, (height - 38) / 2, counted ? room * 0.26 : room * 0.42)
  const cx = counted ? left + r : left + room / 2
  cloth.hoop(p, keeper.name, cx, mid - 10, r, isPresent(keeper))
  if (counted) {
    const start = cx + r + 2, right = x + width - 8, space = right - start
    const across = Math.max(1, Math.floor(space / 9)), n = Math.min(waiting ?? 0, across * Math.floor((height - 39) / 20))
    const rows = Math.ceil(n / across), dy = mid + height * 0.24
    const shade = floss[card.port.flow.tint] ?? ivory
    numberPatch(c, numberOf(waiting), rect(start, y + 10, space - 3, dy - y - 15 - rows * 9), shade)
    for (let i = 0; i < n; i++) button(c, start + i % across * 9 + 4, dy - 6 - Math.floor(i / across) * 9, 3.6, i % 2 === 0 ? '#ffab30' : '#ef552e')
  }
  label(c, keeper.name, rect(x + 7, y + height - 25, width - 14, 18), plain, 14, ivory, 'center', 'name')
  if (height >= 150) label(c, activity(keeper, p.unix), rect(left, y + 5, room, 19), plain, 13, ivory, 'center')
}

export function sew(p: Paint, quilt: Quilt, cloth: Cloth) {
  const { c, width, top: scroll, height, scene } = p
  cloth.cloth(c, rect(0, scroll, width, height), '#485366', false)
  cloth.cloth(c, rect(0, 0, width, quilt.head), '#91433e')
  cloth.cloth(c, rect(0, 0, 179, quilt.head), '#195c59')
  label(c, '조각보', rect(7, 6, 166, 41), felt, 35, ivory, 'center')
  label(c, census(scene), rect(8, 48, 164, 24), plain, 15, ivory, 'center')
  if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다', rect(204, 10, width - 240, 60), plain, 21, ivory)
  for (const r of quilt.regions) if (r.kind === 'ask' && inView(p, r)) top(p, r, r.ask, cloth)
  const peak = Math.max(1, ...quilt.routes.lines.flatMap(l => l.stops.map(s => s.receiver.delivered ?? 0)))
  for (const panel of quilt.panels) {
    if (!inView(p, panel)) continue
    const { flow } = panel.route
    cloth.cloth(c, panel, cotton[flow.tint] ?? navy)
    for (const [i, card] of panel.cards.entries()) {
      const dye = cotton[(flow.tint + (i % 2 ? 5 : 3)) % cotton.length] ?? navy
      cloth.cloth(c, card, dye)
    }
    const a = { x: panel.source.x + panel.source.width / 2, y: panel.y + panel.height / 2 }
    for (const card of panel.cards) {
      const b = { x: card.port.x + 12, y: card.port.y + 12 }
      c.save()
      c.globalAlpha = p.light.line(flow.id, card.stop.receiver.end.keepers) ? 1 : 0.22
      twist(p, a, b, card, peak)
      c.restore()
    }
    c.save()
    c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.39
    spool(p, panel)
    c.restore()
    for (const card of panel.cards) {
      const k = card.stop.keeper
      c.save()
      c.globalAlpha = (k ? p.light.keeper(k.name) : p.light.flow(flow.id)) ? 1 : 0.36
      patch(p, card, cloth)
      c.restore()
    }
  }
  for (const r of quilt.hem) if (inView(p, r)) {
    cloth.cloth(c, r, '#223f56')
    c.save()
    c.globalAlpha = p.light.keeper(r.keeper.name) ? 1 : 0.38
    const x = r.x + r.width / 2
    cloth.hoop(p, r.keeper.name, x, r.y + 27, 19, isPresent(r.keeper))
    if (r.keeper.backlog !== 0) label(c, numberOf(r.keeper.backlog), rect(x + 18, r.y + 10, r.width / 2 - 23, 22), plain, 14, ivory, 'left', 'figure')
    label(c, r.keeper.name, rect(r.x + 6, r.y + 47, r.width - 12, 20), plain, 12, ivory, 'center', 'name')
    c.restore()
  }
  if (!quilt.panels.length) {
    const line = scene.flows === null ? '흐름 미확인' : '흐름이 없습니다'
    label(c, line, rect(10, quilt.head + 8, width - 20, 46), felt, 29, ivory, 'center')
  }
}
