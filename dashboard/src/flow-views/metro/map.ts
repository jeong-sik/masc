import type { Paint } from '../kit/canvas'
import { age, census, disk, flowCount, flowTitle, inView, label, portrait, rect } from '../kit/canvas-words'
import { bend, between, type Point } from '../kit/rail'
import { sourceName, type Route } from '../kit/routes'
import type { Box } from '../look'
import { DAY_SLOTS, type SceneAsk } from '../scene'
import type { MapPage, Strip } from './plan'
import { digits, freeStop, ink, lines, normal, sheet, stop, title, yellow } from './stations'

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
  c.fillStyle = '#25221c30'
  c.fillRect(left, y + height - 1, length, 1)
  if (!flow.on) return
  if (flow.day === null) {
    label(c, '전달 기록 미확인', rect(left, y + h, length, height - h), normal, 12, ink)
    return
  }
  const peak = Math.max(1, ...flow.day.map(n => n ?? 0)), step = length / DAY_SLOTS
  for (const [i, n] of flow.day.entries()) {
    const tall = n === null ? height - h - 6 : n === 0 ? 1 : (height - h - 6) * n / peak
    c.fillStyle = n === null ? '#bebfb7' : colour
    c.fillRect(left + i * step, y + height - 2 - tall, Math.max(1, step - 1), tall)
  }
}

/** The curve and the moving train share their exact control points. */
function rails(p: Paint, s: Strip, max: number) {
  const { c } = p, { flow, number } = s.route
  const sign = s.reverse ? -1 : 1, colour = routeColour(s.route)
  const weight = flow.delivered === null || !flow.on ? 4 : 4 + 22 * Math.sqrt(flow.delivered / max)
  const end = s.stations.at(-1)?.point
  if (!end) return
  const tint = lines[flow.tint] ?? ink
  c.fillStyle = tint + '12'
  c.beginPath()
  c.roundRect(s.x + 2, s.y + 1, s.width - 4, s.height - 2, 19)
  c.fill()
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.24
  const last = { x: s.x + (s.reverse ? 14 : s.width - 14), y: end.y }
  const loop = s.first && s.last && s.stations.length > 1 && number !== 1
  const draw = () => {
    c.beginPath()
    c.moveTo(s.start.x, s.start.y)
    let point = s.start
    for (const station of s.stations) {
      bend(c, point, station.point)
      point = station.point
    }
    c.lineTo(last.x, last.y)
    if (loop) {
      const top = s.y + 10
      c.bezierCurveTo(last.x + sign * 13, last.y, last.x + sign * 13, top, last.x - sign * 14, top)
      c.lineTo(s.start.x + sign * 22, top)
      c.bezierCurveTo(s.start.x, top, s.start.x, top, s.start.x, s.start.y)
    }
    c.stroke()
  }
  c.lineCap = 'round'
  c.lineJoin = 'round'
  if (!flow.on || flow.day === null) c.setLineDash([6, 6])
  c.strokeStyle = '#fffdf5'
  c.lineWidth = weight + 5
  draw()
  c.lineWidth = weight
  c.strokeStyle = colour
  draw()
  if (flow.on && flow.delivered !== null && weight >= 8) {
    c.lineWidth = 2
    c.strokeStyle = '#ffffffd4'
    c.setLineDash([15, 13])
    draw()
  }
  c.setLineDash([])
  if (!s.last) {
    c.beginPath()
    c.moveTo(last.x, last.y)
    c.lineTo(last.x, s.y + s.height)
    c.lineWidth = 5
    c.strokeStyle = colour
    c.stroke()
  }
  const radius = s.first && s.route.number === 1 ? 24 : 17
  badge(p, number, colour, s.start, radius)
  if (s.first) {
    const width = (s.stations[0]?.box.x ?? s.x) - s.x - 8
    if (width > 84) {
      label(c, sourceName(s.route), rect(s.x + 8, s.y + 59, width, 20), normal, 14, ink)
      label(c, flow.name, rect(s.x + 8, s.y + 80, width, s.height - 84), title, 24, ink, 'left', 'two')
    }
  }
  for (const arrival of p.arriving) {
    if (arrival.flow !== flow.id) continue
    const destination = s.stations.findIndex(site => site.stop.receiver.end.key === arrival.end)
    if (destination < 0) continue
    const t = p.progress * (destination + 1), i = Math.floor(t)
    const to = s.stations[i]?.point
    if (!to) continue
    const from = s.stations[i - 1]?.point ?? s.start
    const at = between(from, to, t - i)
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
    stop(p, station, colour, s.reverse)
    c.restore()
  }
}

export function drawMap(p: Paint, page: MapPage) {
  const { c, scene, width, height, top } = p, { legend, routes } = page
  c.fillStyle = sheet
  c.fillRect(0, top, width, height)
  c.fillStyle = '#e3e7d8'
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
  const max = Math.max(1, ...routes.lines.map(l => l.flow.delivered ?? 0))
  for (const strip of page.strips) if (inView(p, strip)) rails(p, strip, max)
  const first = page.free[0]
  if (first) {
    label(c, scene.flows === null ? 'Keeper' : '그룹 수신과 그 밖의 Keeper', rect(first.x, first.y - 30, width - first.x - 15, 30), title, 15, ink)
    for (const site of page.free) if (inView(p, site)) {
      c.save()
      c.globalAlpha = p.light.keeper(site.keeper.name) ? 1 : 0.26
      freeStop(p, site, routes.incoming.get(site.keeper.name))
      c.restore()
    }
  }
}
