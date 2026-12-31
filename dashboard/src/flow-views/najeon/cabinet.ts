import type { Box } from '../look'
import { inside, type Paint } from '../kit/canvas'
import { activity, census, dim, disk, flowCount, flowTitle, inView, label, numberOf, portrait, rect } from '../kit/canvas-words'
import { alongTrail, leavesAt, trailTo, waveAt, type Garland, type Hanging } from '../kit/garland'
import type { Point } from '../kit/rail'
import { isGone, isPresent, type SceneAsk, type SceneKeeper } from '../scene'
import { crown, type Inlay } from './plan'
import { amber, fine, gilt, ivory, lacquer, leaf, leaning, mother, pearl, type peonies, ribbon, seedOf, sign } from './shell'

type Pen = CanvasRenderingContext2D
type Flowers = ReturnType<typeof peonies>
const opal = '#f3c9d2'
const inlaid = (fill: string) => ({ fill, outline: lacquer })

/** A drawer front: black lacquer in a double border of shell, with metal at its corners. */
function drawer(c: Pen, { x, y, width, height }: Box) {
  const g = c.createLinearGradient(x, y, x, y + height)
  g.addColorStop(0, '#2b171b')
  g.addColorStop(0.5, '#1c0f13')
  g.addColorStop(1, '#130a0d')
  c.fillStyle = g
  c.fillRect(x, y, width, height)
  const border = (inset: number, wide: number, seed: number) => {
    const l = x + inset, t = y + inset, r = x + width - inset, b = y + height - inset
    ribbon(c, [{ x: l, y: t }, { x: r, y: t }, { x: r, y: b }, { x: l, y: b }, { x: l, y: t }], () => wide, { hue: 338, light: 0, seed, live: true })
  }
  border(2, 3, 11)
  border(8, 1.4, 60)
  for (const sx of [1, -1]) for (const sy of [1, -1]) {
    c.save()
    c.translate(x + (sx < 0 ? width : 0), y + (sy < 0 ? height : 0))
    c.scale(sx, sy)
    c.beginPath()
    c.moveTo(0, 0)
    c.lineTo(24, 0)
    c.quadraticCurveTo(20, 7, 11, 8)
    c.quadraticCurveTo(10, 11, 8, 11)
    c.quadraticCurveTo(7, 20, 0, 24)
    c.closePath()
    c.fillStyle = '#c9b18a'
    c.fill()
    disk(c, 7, 7, 1.7, '#5a4632')
    c.restore()
  }
}

function question(p: Paint, ask: SceneAsk, box: Box) {
  const { c } = p, { x, y, width, height } = box
  drawer(c, box)
  disk(c, x + 44, y + height / 2, 26, gilt)
  portrait(p, ask.keeper, x + 44, y + height / 2, 24, lacquer, gilt)
  const name = ask.keeper + (ask.canAnswer ? '' : ' · 읽기 전용')
  label(c, name, rect(x + 83, y + 9, width - 115, 18), fine, 13, gilt)
  label(c, ask.text, rect(x + 83, y + 27, width - 110, height - 37), sign, 17, ivory, 'left', 'two')
}

/** A stem is as wide as all that still goes along it, and narrower past each branch. */
function stems(p: Paint, spray: Garland, peak: number, light: number) {
  const { c } = p, { route: { flow }, places, heart, heading, wave } = spray
  const hue = leaning(flow.tint), seed = seedOf(flow.id)
  const sum = (from: number) => places.slice(from).reduce((n, { stop }) => n + (stop.receiver.delivered ?? 0), 0)
  const lit = ({ stop }: Hanging) => p.light.line(flow.id, stop.receiver.end.keepers)
  const wideFor = (n: number) => 4 + 6 * Math.sqrt(Math.min(1, n / peak))
  const clear = (x: number, y: number) => !inside(spray.source, x, y)
    && places.every(({ x: left, y: top, width, height }) => !inside({ x: left, y: top + height - 40, width, height: 40 }, x, y))
  let from = heart.x
  for (const [i, place] of places.entries()) {
    const { receiver } = place.stop, live = flow.on && receiver.delivered !== null
    const to = leavesAt(spray, place), stem: Point[] = []
    for (let x = from; (to - x) * heading > 0; x += heading * 6) stem.push({ x, y: waveAt(wave, x) })
    stem.push({ x: to, y: waveAt(wave, to) })
    c.save()
    c.globalAlpha = places.slice(i).some(lit) ? 1 : 0.24
    ribbon(c, stem, () => wideFor(sum(i)), { hue, light, seed: seed + i * 40, live: flow.on })
    c.globalAlpha = lit(place) ? 1 : 0.24
    // Off the stem, then round the face in one sweep that thins out to nothing.
    const { centre, radius } = place, way = trailTo(spray, place, to), turn = heading * (place.over ? 1 : -1)
    const start = heading === 1 ? Math.PI : 0, round = Math.PI * 1.7
    for (let a = 0.08; a <= round; a += 0.08) {
      const r = radius + 3 * a / round
      way.push({ x: centre.x + r * Math.cos(start + turn * a), y: centre.y + r * Math.sin(start + turn * a) })
    }
    const width = wideFor(receiver.delivered ?? 0)
    ribbon(c, way, part => width * Math.min(1, 2.2 * (1 - part)), { hue, light, seed: seed + i * 40 + 17, live })
    if (live) {
      const away = place.over ? 1 : -1, size = 30 + (seed + i * 7) % 3 * 6, y = waveAt(wave, to)
      if ([10, 26, 40].every(out => clear(to + heading * out, y + away * (8 + out * 0.4)))) leaf(c, to, y, heading === 1 ? away * 0.55 : Math.PI - away * 0.55, size, hue, seed + i * 3, heading === away ? 1 : -1)
    }
    if (p.arriving.some(a => a.flow === flow.id && a.end === receiver.end.key)) {
      const point = alongTrail(trailTo(spray, place), p.progress)
      pearl(c, point.x, point.y, 6, ivory)
    }
    c.restore()
    from = to
  }
}

/** The end of a stem, where a hand can take it. */
function socket(p: Paint, { port, stop }: Hanging) {
  const x = port.x + 12, y = port.y + 12, { flow } = port, { c } = p
  c.save()
  c.globalAlpha = p.light.line(flow.id, stop.receiver.end.keepers) ? 1 : 0.24
  c.beginPath()
  c.moveTo(x, y - 7)
  c.lineTo(x + 5, y)
  c.lineTo(x, y + 7)
  c.lineTo(x - 5, y)
  c.closePath()
  c.fillStyle = flow.canChange ? gilt : '#75625f'
  c.fill()
  c.restore()
}

/** A candle flame over the round: this one works. It is as high as the turn is long. */
function flame(c: Pen, x: number, foot: number, high: number) {
  const tongue = (h: number, w: number, ink: string | CanvasGradient) => {
    c.beginPath()
    c.moveTo(x, foot)
    c.bezierCurveTo(x - w * 1.5, foot - h * 0.2, x - w * 0.5, foot - h * 0.6, x + w * 0.2, foot - h)
    c.bezierCurveTo(x + w * 0.4, foot - h * 0.66, x + w * 1.5, foot - h * 0.3, x, foot)
    c.closePath()
    c.fillStyle = ink
    c.fill()
  }
  const glow = c.createRadialGradient(x, foot - high * 0.4, 0, x, foot - high * 0.4, high * 1.5)
  glow.addColorStop(0, '#ffb54a66')
  glow.addColorStop(1, '#ffb54a00')
  disk(c, x, foot - high * 0.4, high * 1.5, glow)
  tongue(high, high * 0.36, amber)
  tongue(high * 0.58, high * 0.2, '#fff0c0')
}

function medallion(p: Paint, k: SceneKeeper, x: number, y: number, r: number, foot: number, head: number) {
  const { c } = p, high = crown(k, p.unix, head)
  c.save()
  if (!isPresent(k)) c.globalAlpha *= 0.6
  disk(c, x, y, r, '#0c0609')
  portrait(p, k.name, x, y, r - 1, '#24151c', ivory)
  c.restore()
  if (high) flame(c, x, y - foot, high)
}

function pendant(p: Paint, place: Hanging, heading: 1 | -1) {
  const { x, y, width, height, stop, centre, radius } = place, { keeper, receiver } = stop, { c } = p
  const base = y + height - 20
  if (!keeper) {
    const what = stop.transfer ? '↗' + stop.transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '선'
    label(c, what, rect(centre.x - radius + 8, centre.y - 12, 2 * radius - 16, 24), sign, 17, ivory, 'center')
    label(c, receiver.end.title, rect(x + 3, base - 18, width - 6, 18), fine, 14, inlaid(ivory), 'center')
    label(c, numberOf(receiver.delivered) + '건', rect(x + 6, base, width - 12, 17), fine, 13, inlaid(gilt), 'center', 'figure')
    return
  }
  const present = isPresent(keeper), deep = radius > 40
  medallion(p, keeper, centre.x, centre.y, radius - (present ? 7 : 14), radius - 3, 28)
  if (keeper.backlog !== 0) {
    const from = centre.x + heading * (radius + 7), room = heading === 1 ? x + width - from : from - x
    label(c, numberOf(keeper.backlog), rect(heading === 1 ? from : x, centre.y - 24, room, 48), sign, deep ? 42 : 27, inlaid(opal), heading === 1 ? 'left' : 'right', 'figure')
  }
  if (present) label(c, activity(keeper, p.unix), rect(x + 4, base - 17, width - 8, 17), fine, 13, inlaid(gilt), 'center')
  label(c, keeper.name, rect(x + 2, base, width - 4, 19), fine, 14, inlaid(ivory), 'center', 'name')
}

function branch(p: Paint, spray: Garland, flowers: Flowers, max: number, light: number) {
  const { source, heart, route, places, continued } = spray, { x, y, width } = source
  const { flow } = route, { c } = p
  const full = Math.min(heart.y - y - (continued ? 20 : 38), width * 0.56)
  const high = full * (0.62 + 0.38 * Math.sqrt((flow.delivered ?? 0) / max))
  stems(p, spray, max, light)
  for (const place of places) socket(p, place)
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.31
  if (!flow.on) c.globalAlpha *= 0.55
  flowers(c, heart.x, heart.y + 3, high, -spray.heading * 0.16, flow.tint, light)
  label(c, flowTitle(flow), rect(x + 3, heart.y - high * 1.02 - 38, width - 6, 34), sign, continued ? 13 : 17, inlaid(ivory), 'center', 'two')
  if (!continued) label(c, flowCount(flow), rect(x + 6, heart.y + 9, width - 12, 38), sign, route.number === 1 ? 36 : 28, inlaid(mother(flow.tint)), 'center', 'figure')
  c.restore()
  for (const place of places) {
    const k = place.stop.keeper
    c.save()
    c.globalAlpha = (k ? p.light.keeper(k.name) : p.light.flow(flow.id)) ? 1 : 0.33
    pendant(p, place, spray.heading)
    c.restore()
  }
}

export function cabinet(p: Paint, layout: Inlay, flowers: Flowers) {
  const { c, top, width, height, scene } = p
  const at = p.at && !p.stage.still.value ? p.at : null
  const shine = at ? (at.x / width - 0.5) * 2 : -0.32
  const light = c.createRadialGradient(width * 0.43 + shine * width * 0.17, top + (at?.y ?? height * 0.25), 0, width * 0.5, top + height / 2, width * 0.76)
  light.addColorStop(0, '#2c161b')
  light.addColorStop(0.55, '#1a0e12')
  light.addColorStop(1, '#0e0709')
  c.fillStyle = light
  c.fillRect(0, top, width, height)
  c.lineWidth = 1
  ribbon(c, [{ x: 0, y: 40 }, { x: width, y: 40 }], () => 3, { hue: 158, light: shine, seed: 5, live: true })
  label(c, '촛불 자개장', rect(22, 4, 245, 33), sign, 22, gilt)
  label(c, census(scene), rect(width - 329, 6, 307, 28), fine, 16, ivory, 'right')
  if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다',
    rect(262, 6, width - 540, 28), fine, 15, gilt, 'center')
  if (!layout.sprays.length) label(c, scene.flows === null ? '흐름 미확인' : '흐름이 없습니다',
    rect(10, layout.start + 10, width - 20, 43), sign, 24, ivory, 'center')
  for (const spray of layout.sprays) if (inView(p, spray)) branch(p, spray, flowers, layout.peak, shine)
  for (const r of layout.edge) if (inView(p, r)) {
    const x = r.x + r.width / 2
    c.save()
    dim(p, r, 0.34)
    medallion(p, r.keeper, x, r.y + 27, 17, 15, 12)
    if (r.keeper.backlog !== 0) label(c, numberOf(r.keeper.backlog), rect(x + 21, r.y + 15, r.width / 2 - 22, 24), fine, 14, opal, 'left', 'figure')
    label(c, r.keeper.name, rect(r.x + 2, r.y + 50, r.width - 4, 18), fine, 13, ivory, 'center', 'name')
    c.restore()
  }
  for (const r of layout.regions) if (r.kind === 'ask' && inView(p, r)) {
    c.save()
    dim(p, r, 0.51)
    question(p, r.ask, r)
    c.restore()
  }
}
