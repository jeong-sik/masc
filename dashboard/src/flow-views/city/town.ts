import { bodyOf, spritesOf, type Sprites } from '../kit/candles/sprites'
import type { Candle } from '../candle'
import type { Paint } from '../kit/canvas'
import { activity, census, dim, disk, flowCount, flowTitle, font, inView, label, numberOf, portrait, rect } from '../kit/canvas-words'
import { alongTrail, carriedBy, limbsOf, trafficOf, trailTo, type Garland, type Hanging } from '../kit/garland'
import type { Point } from '../kit/rail'
import { sourceName } from '../kit/routes'
import type { Box, LookStage } from '../look'
import { isGone, type SceneKeeper } from '../scene'
import { bay } from './bay'
import { building, fog, halo, quad, tone } from './land'
import { depotFor, type District } from './plan'

type Pen = CanvasRenderingContext2D
const neon = font('look-city-sign, sans-serif', 800), small = font('look-city-words, sans-serif', 600)
const ivory = '#fff8de', dark = '#140f2c'

function plaque(c: Pen, box: Box, colour: string, radius = 6) {
  c.fillStyle = colour
  c.beginPath()
  c.roundRect(box.x, box.y, box.width, box.height, radius)
  c.fill()
}

/** One smooth band along a way, drawn at once so that no joint shows. */
function band(c: Pen, way: readonly Point[], colour: string, width: number) {
  c.strokeStyle = colour
  c.lineWidth = width
  c.beginPath()
  for (const [i, { x, y }] of way.entries()) { if (i) c.lineTo(x, y); else c.moveTo(x, y) }
  c.stroke()
}

/** Bridges of light. All kerbs come before all lanes, so that a fork is one piece. */
function street(p: Paint, avenue: Garland, peak: number) {
  const { c } = p, { flow } = avenue.route, limbs = limbsOf(avenue)
  const shade = flow.on ? tone(flow.tint) : '#b0a0ae'
  const lit = ({ stop }: Hanging) => p.light.line(flow.id, stop.receiver.end.keepers)
  const wide = (n: number) => 2 + 7 * Math.sqrt(Math.min(1, n / peak))
  const parts = limbs.flatMap(({ place, stem, ahead, branch }) => [
    { way: stem, traffic: trafficOf(flow, ahead), bright: ahead.some(lit), size: wide(ahead.reduce((n, { stop }) => n + (stop.receiver.delivered ?? 0), 0)) },
    { way: [...branch, houseOf(place, avenue.heading)], traffic: trafficOf(flow, [place]), bright: lit(place), size: wide(place.stop.receiver.delivered ?? 0) },
  ])
  c.save()
  c.lineCap = c.lineJoin = 'round'
  for (const [colour, more] of [['#0b1024', 11], [shade + '66', 8], ['#33203a', 4]] as const) for (const { way, bright, size } of parts) {
    c.globalAlpha = bright ? 1 : 0.23
    band(c, way, colour, size + more)
  }
  for (const { way, traffic, bright, size } of parts) {
    c.globalAlpha = bright ? 1 : 0.23
    c.setLineDash(traffic === 'broken' ? [5, 7] : [])
    band(c, way, shade, size)
    // Light runs down the middle where something came.
    if (traffic === 'full') band(c, way, ivory, 1)
  }
  c.setLineDash([])
  for (const { place } of limbs) {
    const { port, stop } = place, x = port.x + 12, y = port.y + 12
    c.globalAlpha = lit(place) ? 1 : 0.23
    halo(c, x, y, 15, shade)
    disk(c, x, y, 7, dark)
    disk(c, x, y, 5, shade)
    if (flow.canChange) disk(c, x, y, 2.5, dark)
    if (!p.arriving.some(a => a.flow === flow.id && a.end === stop.receiver.end.key)) continue
    const at = alongTrail(trailTo(avenue, place), p.progress)
    halo(c, at.x, at.y, 14, fog)
    disk(c, at.x, at.y, 3.5, ivory)
  }
  c.restore()
}

/** Where the house of a place stands: beside its bridge. */
const houseOf = ({ centre, port }: Hanging, heading: 1 | -1): Point => ({ x: (centre.x + port.x + 12) / 2 + heading * 30, y: centre.y })

/** Words on the water below a house. They need no board: the water is dark. */
function ticket(c: Pen, { x, y }: Point, width: number, title: string, last: string, colour: string, name = false) {
  label(c, title, rect(x - width / 2 + 2, y + 8, width - 4, 18), neon, 15, { fill: ivory, outline: dark }, 'center', name ? 'name' : 'line')
  label(c, last, rect(x - width / 2 + 2, y + 25, width - 4, 16), small, 13, { fill: colour, outline: dark }, 'center')
}

/** A lit kerb around a house. */
function square(c: Pen, { x, y }: Point, colour: string, reach = 38) {
  const rise = reach * 0.42
  quad(c, '#0d1026', x, y + 7, -reach, -rise, reach, -rise)
  quad(c, colour, x, y + 3, -reach, -rise, reach, -rise)
  quad(c, '#2b2944', x, y + 1.5, -reach + 2, -rise + 0.8, reach - 2, -rise + 0.8)
}

/** The source is the tallest house on its island. A bigger one has sent more. */
function depot(p: Paint, avenue: Garland, peak: number) {
  const { c } = p, { route, heart, source: site, continued } = avenue, { flow } = route
  const { x, y } = heart, hue = flow.on ? tone(flow.tint) : '#bdb1ca'
  if (continued) {
    square(c, heart, hue, 28)
    building(c, x, y - 3, 14, 26, hue, hue, false)
    ticket(c, heart, site.width, flowTitle(flow), '', hue)
    return
  }
  const source = depotFor(route.sources), sent = Math.sqrt(carriedBy(flow) / peak)
  const size = (y - site.y - 40) / 92 * (0.72 + 0.28 * sent)
  halo(c, x, y - 40 * size, 92 * size, hue)
  c.save()
  c.translate(x, y)
  c.scale(size, size)
  square(c, { x: 0, y: 0 }, hue, 46)
  building(c, 0, -4, 29, 14, hue, hue, false)
  if (source.kind === 'antenna') {
    building(c, 0, -21, 12, 18, hue, hue, false)
    c.lineWidth = 2
    c.strokeStyle = hue
    for (const dir of [-1, 1]) {
      c.beginPath()
      c.moveTo(11 * dir, -31)
      c.lineTo(0, -67)
      c.stroke()
      for (const r of [10, 16]) {
        c.beginPath()
        const a = dir === 1 ? 0 : Math.PI
        c.arc(0, -62, r, a - 0.67, a + 0.67)
        c.stroke()
      }
    }
    disk(c, 0, -67, 3, ivory)
  } else if (source.kind === 'portrait') {
    building(c, 0, -21, 15, 19, hue, hue, false)
    disk(c, 0, -56, 20, hue)
    portrait(p, source.name, 0, -56, 18, dark, ivory)
  } else {
    for (const dx of [-16, 16]) building(c, dx, -22, 9, 20, hue, hue, false)
    building(c, 0, -24, 12, 32, hue, hue, false)
    halo(c, 0, -65, 18, hue)
    disk(c, 0, -65, 3, ivory)
  }
  c.restore()
  const big = route.number === 1
  label(c, flowCount(flow), rect(site.x, y - 84 * size - (big ? 38 : 30), site.width, big ? 40 : 32), neon, big ? 38 : 28, { fill: hue, outline: dark }, 'center', 'figure')
  ticket(c, heart, site.width, flowTitle(flow), sourceName(route), hue)
}

/** Portal on a route with no personal address here. The plaque opens the
 * shared flow card; the road terminal is a separate draggable target. */
function stop(p: Paint, home: Hanging, foot: Point, hue: string) {
  const { c } = p, { receiver, transfer } = home.stop
  const { x, y } = foot
  square(c, foot, hue, 32)
  for (const dx of [-14, 14]) building(c, x + dx, y - 11, 12, 28, hue, hue, true)
  const badge = rect(x - 32, y - 65, 64, 23)
  plaque(c, badge, '#211532')
  label(c, transfer ? '↗ ' + transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '수신처',
    badge, neon, 15, hue, 'center')
  ticket(c, foot, 2 * Math.min(x - home.x, home.x + home.width - x), receiver.end.title, numberOf(receiver.delivered) + '건', hue)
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

function tower(p: Paint, site: Box, foot: Point, k: SceneKeeper, sprites: Sprites, tint: string) {
  const { c } = p
  const running = k.activity === 'turning', { name, backlog } = k
  const glow = p.light.near === name ? '#8dffc5' : tint
  const { x, y } = foot
  const height = Math.min(118, y - site.y), body = p.stage.candle(name)
  const unit = Math.floor(Math.min(running ? 58 : 40, height * (running ? 0.44 : 0.345)))
  const size = bodyOf(body, unit), floors = height * (running ? 0.28 : 0.12)
  const base = y - 9 - floors
  square(c, foot, glow, running ? 38 : 30)
  if (running) halo(c, x, y - height * 0.4, height * 0.7, glow)
  building(c, x, y - 4, size.half + 4, floors, glow, glow, !running)
  if (body) {
    const s = sprites.of(name, unit, running ? 'awake' : 'out')
    if (running) flame(c, sprites, name, x, base - size.tall, unit)
    c.drawImage(s.canvas, x - s.foot.x, base - s.foot.y, s.width, s.height)
  } else portrait(p, name, x, base - size.tall / 2, size.half, dark, ivory)
  if (backlog !== 0) {
    const w = Math.min(54, site.x + site.width - x - size.half - 6)
    const tag = rect(x + size.half + 6, y - 34, w, 24)
    halo(c, tag.x + w * 0.5, tag.y + 12, 23, '#f64236')
    plaque(c, tag, backlog === null ? '#443054' : '#b82d31')
    label(c, numberOf(backlog), rect(tag.x + 2, tag.y, w - 4, 24), neon, 20, ivory, 'center', 'figure')
  }
  ticket(c, foot, 2 * Math.min(x - site.x, site.x + site.width - x), name, activity(k, p.unix), running ? fog : '#cbc9e2', true)
}

export function town(stage: LookStage) {
  const backdrop = bay(houseOf), sprites = spritesOf(stage.candle)
  let known = new Map<string, Candle | null>()
  return (p: Paint, map: District) => {
    const { c, scene, width } = p
    const cold = known.size !== scene.keepers.length || scene.keepers.some(k => known.get(k.name) !== stage.candle(k.name))
    if (cold) {
      sprites.forget(2)
      known = new Map(scene.keepers.map(k => [k.name, stage.candle(k.name)]))
    }
    backdrop(p, map)
    for (const road of map.streets) {
      if (!inView(p, road)) continue
      street(p, road, map.peak)
      c.save()
      c.globalAlpha = p.light.flow(road.route.flow.id) ? 1 : 0.47
      depot(p, road, map.peak)
      c.restore()
      const tint = tone(road.route.flow.tint)
      for (const plot of road.places) {
        const { keeper } = plot.stop, foot = houseOf(plot, road.heading)
        c.save()
        c.globalAlpha = (keeper ? p.light.keeper(keeper.name) : p.light.flow(road.route.flow.id)) ? 1 : 0.48
        if (keeper) tower(p, plot, foot, keeper, sprites, tint)
        else stop(p, plot, foot, tint)
        c.restore()
      }
    }
    for (const plot of map.edge) if (inView(p, plot)) {
      c.save()
      c.globalAlpha = p.light.keeper(plot.keeper.name) ? 1 : 0.49
      tower(p, plot, plot.foot, plot.keeper, sprites, '#a8c2ff')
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
