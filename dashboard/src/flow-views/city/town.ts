import { bodyOf, spritesOf, type Sprites } from '../kit/candles/sprites'
import type { Candle } from '../candle'
import type { Paint } from '../kit/canvas'
import { activity, census, dim, disk, flowCount, flowTitle, font, inView, label, numberOf, portrait, rect } from '../kit/canvas-words'
import { bend, between, type Point } from '../kit/rail'
import { sourceName, type Route } from '../kit/routes'
import type { Box, LookStage } from '../look'
import { isGone, type SceneKeeper } from '../scene'
import { building, fog, halo, land, quad, tone } from './land'
import { depotFor, type Avenue, type Destination, type District, type Plot } from './plan'

type Pen = CanvasRenderingContext2D
const neon = font('look-city-sign, sans-serif', 800), small = font('look-city-words, sans-serif', 600)
const ivory = '#fff8de', dark = '#140f2c'

function plaque(c: Pen, box: Box, colour: string, radius = 6) {
  c.fillStyle = colour
  c.beginPath()
  c.roundRect(box.x, box.y, box.width, box.height, radius)
  c.fill()
}

function street(p: Paint, avenue: Avenue, peak: number) {
  const { c } = p, { homes, depot, route } = avenue, { flow } = route
  const shade = flow.on ? tone(flow.tint) : '#b0a0ae'
  const size = 2 + 8 * Math.sqrt((flow.delivered ?? 0) / peak)
  const path: Point[] = [depot.foot]
  for (const { port, foot } of homes) path.push({ x: port.x + 12, y: port.y + 12 }, foot)
  const draw = (colour: string, width: number) => {
    c.strokeStyle = colour
    c.lineWidth = width
    c.beginPath()
    let from = depot.foot
    c.moveTo(from.x, from.y)
    for (const to of path.slice(1)) { bend(c, from, to); from = to }
    c.stroke()
  }
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.23
  draw('#19152c', size + 11)
  draw(shade + '77', size + 8)
  draw('#48283b', size + 4)
  if (!flow.on || flow.delivered == null) c.setLineDash([5, 4])
  draw(shade, size)
  draw(ivory, 1)
  c.setLineDash([])
  for (const [i, home] of homes.entries()) {
    const { port, stop } = home, { receiver } = stop
    const x = port.x + 12, y = port.y + 12
    halo(c, x, y, 15, shade)
    disk(c, x, y, 8, dark)
    disk(c, x, y, 6, shade)
    if (flow.canChange) disk(c, x, y, 3.5, dark)
    const arrival = p.arriving.find(a => a.flow === flow.id && a.end === receiver.end.key)
    if (!arrival) continue
    const steps = 2 * i + 2, position = p.progress * steps, j = Math.floor(position)
    const from = path[j], to = path[j + 1]
    if (!from || !to) continue
    const point = between(from, to, position - j)
    halo(c, point.x, point.y, 11, fog)
    disk(c, point.x, point.y, 3, ivory)
  }
  c.restore()
}

function ticket(c: Pen, lot: Plot, title: string, last: string, colour: string, name = false) {
  const { foot } = lot, width = Math.min(lot.width - 5, 214), x = foot.x - width / 2
  const box = rect(x, foot.y + 6, width, 33)
  plaque(c, box, '#110f27e8', 5)
  label(c, title, rect(x + 4, box.y, width - 8, 17), neon, 14, ivory, 'center', name ? 'name' : 'line')
  label(c, last, rect(x + 4, box.y + 16, width - 8, 15), small, 12, colour, 'center')
}

function neighbourhood(c: Pen, p: Point, colour: string) {
  const { x, y } = p
  quad(c, '#16142a', x, y + 5, -47, -19, 47, -19)
  quad(c, colour, x, y + 2, -46, -19, 46, -19)
  quad(c, '#302b45', x, y + 1, -45, -19, 45, -19)
  for (const side of [-1, 1]) for (let i = 0; i < 6; i++) {
    c.fillStyle = i % 2 ? fog : colour
    c.fillRect(x + side * (9 + i * 6), y - 6 - i * 2.5, 2.1, 1.6)
  }
}

function depot(p: Paint, site: Plot, route: Route) {
  const { c } = p, { flow } = route, { x, y } = site.foot
  const hue = flow.on ? tone(flow.tint) : '#bdb1ca'
  const source = depotFor(route.sources)
  neighbourhood(c, site.foot, hue)
  building(c, x, y - 4, 29, 14, hue, hue, false)
  if (source.kind === 'antenna') {
    c.lineWidth = 2
    c.strokeStyle = hue
    for (const dir of [-1, 1]) {
      c.beginPath()
      c.moveTo(x + 11 * dir, y - 31)
      c.lineTo(x, y - 67)
      c.stroke()
      for (const r of [10, 16]) {
        c.beginPath()
        const a = dir === 1 ? 0 : Math.PI
        c.arc(x, y - 62, r, a - 0.67, a + 0.67)
        c.stroke()
      }
    }
    building(c, x, y - 25, 12, 18, hue, hue, false)
    halo(c, x, y - 67, 18, hue)
    disk(c, x, y - 67, 3, ivory)
  } else if (source.kind === 'portrait') {
    building(c, x, y - 21, 15, 19, hue, hue, false)
    disk(c, x, y - 53, 20, hue)
    portrait(p, source.name, x, y - 53, 18, dark, ivory)
  } else {
    for (const dx of [-16, 16]) building(c, x + dx, y - 24, 9, 20, hue, hue, false)
    building(c, x, y - 26, 12, 32, hue, hue, false)
    halo(c, x, y - 65, 18, hue)
    disk(c, x, y - 65, 3, ivory)
  }
  const w = Math.min(112, site.width - 8)
  const bill = rect(x - w / 2, Math.max(site.y + 2, y - 112), w, 24)
  plaque(c, bill, hue)
  label(c, flowCount(flow), rect(bill.x + 3, bill.y - 1, w - 6, 26), neon, 22, dark, 'center', 'figure')
  ticket(c, site, flowTitle(flow), sourceName(route), hue)
}

/** Portal on a route with no personal address here. The plaque opens the
 * shared flow card; the road terminal is a separate draggable target. */
function stop(p: Paint, home: Destination, hue: string) {
  const { c } = p, { receiver, transfer } = home.stop
  const { x, y } = home.foot
  neighbourhood(c, home.foot, hue)
  for (const dx of [-14, 14]) building(c, x + dx, y - 11, 12, 28, hue, hue, true)
  const badge = rect(x - 32, y - 65, 64, 23)
  plaque(c, badge, '#211532')
  label(c, transfer ? '↗ ' + transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '수신처',
    badge, neon, 15, hue, 'center')
  ticket(c, home, receiver.end.title, numberOf(receiver.delivered) + '건', hue)
}

function flame(c: Pen, source: Sprites, name: string, x: number, y: number, unit: number) {
  const fire = source.flameOf(name)
  halo(c, x, y - 0.14 * unit, unit * 0.9, fire.outer)
  const burn = (dx: number, ratio: number) => {
    c.save()
    c.translate(x + dx, y)
    c.scale(unit * ratio, unit * ratio)
    c.beginPath()
    c.moveTo(fire.lean, -0.46)
    c.bezierCurveTo(0.02, -0.32, -0.28, -0.14, 0, 0.03)
    c.bezierCurveTo(0.26, -0.13, 0.02, -0.22, fire.lean, -0.46)
    c.fillStyle = fire.outer
    c.fill()
    disk(c, 0, -0.11, 0.079, fire.heart)
    c.restore()
  }
  if (fire.twin) { burn(-unit * 0.09, fire.size * 0.82); burn(unit * 0.09, fire.size * 0.73) }
  else burn(0, fire.size)
}

function tower(p: Paint, site: Plot, k: SceneKeeper, sprites: Sprites, tint: string) {
  const { c } = p
  const running = k.activity === 'turning', { name, backlog } = k
  const glow = p.light.near === name ? '#8dffc5' : tint
  const { x, y } = site.foot
  const height = y - site.y, body = p.stage.candle(name)
  const unit = Math.floor(Math.min(running ? 58 : 40, height * (running ? 0.44 : 0.345)))
  const size = bodyOf(body, unit), floors = height * (running ? 0.28 : 0.12)
  const base = y - 9 - floors
  neighbourhood(c, site.foot, glow)
  if (running) halo(c, x, y - height * 0.4, height * 0.7, glow)
  building(c, x, y - 4, size.half + 4, floors, glow, glow, !running)
  if (body) {
    const s = sprites.of(name, unit, running ? 'awake' : 'out')
    if (running) flame(c, sprites, name, x, base - size.tall, unit)
    c.drawImage(s.canvas, x - s.foot.x, base - s.foot.y, s.width, s.height)
  } else portrait(p, name, x, base - size.tall / 2, size.half, dark, ivory)
  if (backlog !== 0) {
    const w = Math.min(59, site.width * 0.39)
    const tag = rect(x + 7, y - 29, w, 24)
    halo(c, tag.x + w * 0.5, tag.y + 12, 23, '#f64236')
    plaque(c, tag, backlog === null ? '#443054' : '#b82d31')
    label(c, numberOf(backlog), rect(tag.x + 2, tag.y, w - 4, 24), neon, 20, ivory, 'center', 'figure')
  }
  ticket(c, site, name, activity(k, p.unix), running ? fog : '#cbc9e2', true)
}

export function town(stage: LookStage) {
  const backdrop = land(), sprites = spritesOf(stage.candle)
  let known = new Map<string, Candle | null>()
  return (p: Paint, map: District) => {
    const { c, scene, width } = p
    const cold = known.size !== scene.keepers.length || scene.keepers.some(k => known.get(k.name) !== stage.candle(k.name))
    if (cold) {
      sprites.forget(2)
      known = new Map(scene.keepers.map(k => [k.name, stage.candle(k.name)]))
    }
    backdrop(p)
    for (const road of map.streets) {
      if (!inView(p, { ...road.depot, y: road.depot.y - 18, height: road.depot.height + 36 })) continue
      street(p, road, map.peak)
      c.save()
      c.globalAlpha = p.light.flow(road.route.flow.id) ? 1 : 0.47
      depot(p, road.depot, road.route)
      c.restore()
      const tint = tone(road.route.flow.tint)
      for (const plot of road.homes) {
        const { keeper } = plot.stop
        c.save()
        c.globalAlpha = (keeper ? p.light.keeper(keeper.name) : p.light.flow(road.route.flow.id)) ? 1 : 0.48
        if (keeper) tower(p, plot, keeper, sprites, tint)
        else stop(p, plot, tint)
        c.restore()
      }
    }
    for (const plot of map.edge) if (inView(p, plot)) {
      c.save()
      c.globalAlpha = p.light.keeper(plot.keeper.name) ? 1 : 0.49
      tower(p, plot, plot.keeper, sprites, '#a8c2ff')
      c.restore()
    }
    if (p.top >= map.sign + 56) return
    if (!map.streets.length) {
      const box = rect(20, map.sign + 5, width - 40, 40)
      plaque(c, box, '#160e2fcf')
      label(c, scene.flows === null ? '흐름 미확인' : '흐름이 없습니다', box, neon, 21, ivory, 'center')
    }
    plaque(c, rect(width - 200, 11, 189, 65), '#271630ec')
    label(c, '촛불시티', rect(width - 200, 12, 189, 35), neon, 23, fog, 'center')
    label(c, census(scene), rect(width - 200, 47, 189, 23), small, 15, ivory, 'center')
    if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다', rect(19, 12, width - 248, 64), small, 16, ivory)
    for (const r of map.regions) if (r.kind === 'ask' && inView(p, r)) {
      c.save()
      dim(p, r, 0.55)
      plaque(c, r, '#391829e8', 13)
      portrait(p, r.ask.keeper, r.x + 34, r.y + r.height / 2, 24, '#351329', ivory)
      label(c, r.ask.keeper + (r.ask.canAnswer ? '' : ' · 읽기 전용'), rect(r.x + 68, r.y + 4, r.width - 78, 17), small, 13, fog)
      label(c, r.ask.text, rect(r.x + 68, r.y + 21, r.width - 80, 39), neon, 16, ivory, 'left', 'two')
      c.restore()
    }
  }
}
