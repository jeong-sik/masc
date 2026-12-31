import type { Paint } from '../kit/canvas'
import { activity, census, dim, disk, flowCount, flowTitle, font, inView, label, numberOf, portrait, rect } from '../kit/canvas-words'
import { oklch } from '../kit/colour'
import { carriedBy, trafficOf } from '../kit/garland'
import { needsQueueSpace } from '../kit/places'
import type { Point } from '../kit/rail'
import type { Box } from '../look'
import { isGone, isPresent, type SceneAsk } from '../scene'
import { MOON, onOrbit, type Moon, type Sky, type System } from './plan'

type Pen = CanvasRenderingContext2D
const plain = font('look-carbon-text, sans-serif', 500), strong = font('look-carbon-text, sans-serif', 700)
const white = '#ffffff', soft = '#bcc4d3', dark = '#14171d', disc = '#1f232c', busy = '#ffb4a9', sky = '#a9c8ff'
/** The hue of each flow, and the one its spark turns to. */
const HUES = [[262, 303], [24, 356], [84, 54], [158, 200], [306, 344], [50, 18], [200, 242], [350, 312],
  [232, 268], [122, 160], [284, 246], [36, 74], [178, 140], [328, 288], [68, 104], [142, 96]] as const
const huesOf = (tint: number) => HUES[tint % HUES.length] ?? HUES[0], hueOf = (tint: number) => huesOf(tint)[0]
const quiet = 260

/** A star with four points, from 0, 0. */
function four(c: Pen, { x, y }: Point, r: number) {
  const k = 0.13 * r, m = k * 2.1
  c.beginPath()
  c.moveTo(x, y - r)
  c.bezierCurveTo(x + k, y - m, x + m, y - k, x + r, y)
  c.bezierCurveTo(x + m, y + k, x + k, y + m, x, y + r)
  c.bezierCurveTo(x - k, y + m, x - m, y + k, x - r, y)
  c.bezierCurveTo(x - m, y - k, x - k, y - m, x, y - r)
  c.closePath()
}

function spark(c: Pen, at: Point, r: number, [hue, turned]: readonly [number, number]) {
  const glow = c.createRadialGradient(at.x, at.y, 0, at.x, at.y, r * 1.7)
  glow.addColorStop(0, oklch([0.72, 0.16, hue], 0.4))
  glow.addColorStop(0.5, oklch([0.72, 0.16, hue], 0.1))
  glow.addColorStop(1, oklch([0.72, 0.16, hue], 0))
  disk(c, at.x, at.y, r * 1.7, glow)
  const body = c.createLinearGradient(at.x - r * 0.6, at.y - r * 0.6, at.x + r * 0.6, at.y + r * 0.6)
  body.addColorStop(0, oklch([0.97, 0.02, hue]))
  body.addColorStop(0.35, oklch([0.83, 0.11, hue]))
  body.addColorStop(1, oklch([0.76, 0.14, turned]))
  c.fillStyle = body
  four(c, at, r)
  c.fill()
}

function arc(c: Pen, { heart, rx, ry }: System, from: number, to: number) {
  c.beginPath()
  c.ellipse(heart.x, heart.y, rx, ry, 0, from, to)
  c.stroke()
}

/** What a day brought to this one: a tail that grows out of the dark up to its port. */
function tail(p: Paint, system: System, moon: Moon, peak: number) {
  const { c } = p, { flow } = system.route, { stop, way: [from, to], port } = moon, { receiver } = stop
  const lit = p.light.line(flow.id, receiver.end.keepers), hue = flow.on ? hueOf(flow.tint) : quiet
  const colour = flow.on ? oklch([0.77, 0.145, hue]) : '#8d96a6', traffic = trafficOf(flow, [moon])
  c.save()
  const strength = lit ? 1 : 0.2
  if (traffic === 'full') {
    const wide = 4 + 9 * Math.sqrt(Math.min(1, (receiver.delivered ?? 0) / peak)), parts = 28
    const start = onOrbit(system, from), end = onOrbit(system, to), light = c.createLinearGradient(start.x, start.y, end.x, end.y)
    light.addColorStop(0, oklch([0.77, 0.145, hue], 0.05))
    light.addColorStop(0.55, oklch([0.77, 0.145, hue], 0.6))
    light.addColorStop(1, oklch([0.82, 0.13, hue]))
    c.globalAlpha = strength
    c.fillStyle = light
    c.beginPath()
    // Out along one edge and back along the other: they part as it nears its port.
    for (let i = 0; i <= 2 * parts + 1; i++) {
      const out = i <= parts, part = (out ? i : 2 * parts + 1 - i) / parts, a = from + (to - from) * part
      const half = (1 + (wide - 1) * part) / 2 * (out ? 1 : -1), long = Math.hypot(system.ry * Math.cos(a), system.rx * Math.sin(a)), { x, y } = onOrbit(system, a)
      c.lineTo(x + system.ry * Math.cos(a) / long * half, y + system.rx * Math.sin(a) / long * half)
    }
    c.fill()
  } else {
    c.globalAlpha = strength
    c.strokeStyle = colour
    c.lineWidth = traffic === 'bare' ? 7 : 3.5
    c.setLineDash(traffic === 'bare' ? [] : [3, 9])
    c.lineCap = traffic === 'bare' ? 'butt' : 'round'
    arc(c, system, from, to)
    if (traffic === 'bare') {
      // Nothing came: hollow, because a thin tail could also have carried a little.
      c.globalAlpha = 1
      c.strokeStyle = dark
      c.lineWidth = 3.6
      arc(c, system, from - 0.02, to)
    }
  }
  c.setLineDash([])
  c.globalAlpha = strength
  disk(c, port.x + 12, port.y + 12, 6.5, dark)
  disk(c, port.x + 12, port.y + 12, 4.5, flow.canChange ? colour : '#6d7686')
  c.restore()
}

function core(p: Paint, { route, continued, heart, core: room }: System, peak: number) {
  const { c } = p, { flow } = route, hue = flow.on ? hueOf(flow.tint) : quiet, scale = room.width / 164
  const full = (continued ? 26 : 58) * scale, r = continued ? full : full * (0.55 + 0.45 * Math.sqrt(Math.min(1, carriedBy(flow) / peak)))
  const at = { x: heart.x, y: heart.y - 28 * scale }
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.22
  if (flow.on) spark(c, at, r, huesOf(flow.tint))
  else {
    c.strokeStyle = soft
    c.lineWidth = 1.6
    c.setLineDash([3, 4])
    four(c, at, r)
    c.stroke()
    c.setLineDash([])
  }
  const under = at.y + r + 4, size = (route.number === 1 ? 34 : 27)
  if (!continued) label(c, flowCount(flow), rect(room.x, under, room.width, size), strong, size, white, 'center', 'figure')
  label(c, flowTitle(flow), rect(room.x + 9, under + (continued ? 4 : size + 1), room.width - 18, 34), strong, continued ? 14 : 16,
    { fill: flow.on ? oklch([0.89, 0.07, hue]) : soft, outline: dark }, 'center', 'two')
  c.restore()
}

function moonOf(p: Paint, { route: { flow } }: System, moon: Moon) {
  const { c } = p, { stop: { keeper, receiver, transfer }, point: { x, y }, label: words, align } = moon
  const colour = flow.on ? oklch([0.77, 0.145, hueOf(flow.tint)]) : '#8d96a6'
  const name = rect(words.x, words.y + words.height - 21, words.width, 20), over = rect(words.x, words.y, words.width, 26)
  if (!keeper) {
    // A Keeper that already stands at another spark, a group, or an address that is no Keeper.
    const r = MOON - 9
    disk(c, x, y, r + 1.6, colour)
    disk(c, x, y, r, disc)
    const sign = transfer !== null ? '↗' + transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '선'
    label(c, sign, rect(x - r + 3, y - 12, 2 * r - 6, 24), strong, 15, white, 'center')
    label(c, numberOf(receiver.delivered) + '건', rect(over.x, over.y + 5, over.width, 20), plain, 14, soft, align, 'figure')
    label(c, receiver.end.title, name, plain, 15, white, align, 'name')
    return
  }
  const awake = isPresent(keeper), near = p.light.near === keeper.name, r = awake || near ? MOON : MOON - 6
  disk(c, x, y, r, near ? white : awake ? colour : '#5a6374')
  disk(c, x, y, r - (near ? 3 : 1.8), disc)
  c.save()
  if (!awake && !near) c.globalAlpha *= 0.62
  portrait(p, keeper.name, x, y, r - 4, disc, white)
  c.restore()
  label(c, keeper.name, name, plain, 15, white, align, 'name')
  if (keeper.backlog === 0) {
    if (awake) label(c, activity(keeper, p.unix), rect(over.x, over.y + 6, over.width, 20), plain, 14, soft, align)
    return
  }
  const count = numberOf(keeper.backlog), ink = needsQueueSpace(keeper) ? busy : white
  label(c, count, over, strong, 28, ink, align, 'figure')
  if (!awake) return
  c.font = strong(Math.min(28, over.height / 1.1))
  const taken = c.measureText(count).width + 9
  label(c, activity(keeper, p.unix), rect(align === 'left' ? over.x + taken : over.x, over.y + 6, over.width - taken, 18), plain, 13, soft, align)
}

function question(p: Paint, box: Box, ask: SceneAsk) {
  const { c } = p, { x, y, width, height } = box, middle = y + height / 2
  c.fillStyle = '#262b36'
  c.beginPath()
  c.roundRect(x, y, width, height, 16)
  c.fill()
  portrait(p, ask.keeper, x + 38, middle, 23, disc, white)
  label(c, ask.keeper + (ask.canAnswer ? '' : ' · 읽기 전용'), rect(x + 72, y + 9, width - 116, 18), plain, 13, soft)
  label(c, ask.text, rect(x + 72, y + 27, width - 90, height - 34), strong, 17, white, 'left', 'two')
  spark(c, { x: x + width - 24, y: y + 20 }, 10, huesOf(0))
}

/** Three veils of light behind everything, and a few far stars. They stay where they are while the page moves. */
function night(p: Paint) {
  const { c, width, height, top } = p
  const deep = c.createRadialGradient(width * 0.38, top + height * 0.28, 0, width * 0.4, top + height * 0.4, width * 0.8)
  deep.addColorStop(0, '#232a3b')
  deep.addColorStop(0.5, '#171a21')
  deep.addColorStop(1, '#101114')
  c.fillStyle = deep
  c.fillRect(0, top, width, height)
  c.save()
  c.translate(0, top)
  c.scale(width / 1280, height / 760)
  c.lineCap = 'round'
  for (const [path, colour, wide] of [
    [[-60, 540, 260, 300, 420, 660, 720, 410, 1080, 180, 1340, 300], '#3a6bff', 190],
    [[-60, 650, 300, 420, 520, 720, 820, 520, 1100, 300, 1340, 430], '#a24dff', 140],
    [[120, 730, 460, 570, 700, 760, 1010, 610, 1100, 560, 1200, 560], '#22b58c', 120],
  ] as const) {
    const [ax, ay, bx, by, cx, cy, dx, dy, ex, ey, fx, fy] = path
    c.strokeStyle = colour
    c.globalAlpha = 0.017
    for (let i = 1; i <= 12; i++) {
      c.lineWidth = wide * i / 12
      c.beginPath()
      c.moveTo(ax, ay)
      c.bezierCurveTo(bx, by, cx, cy, dx, dy)
      c.quadraticCurveTo(ex, ey, fx, fy)
      c.stroke()
    }
  }
  c.restore()
  for (let i = 0; i < 26; i++) {
    c.globalAlpha = 0.2 + i % 3 * 0.12
    disk(c, (i * 197 + 61) % 1280 / 1280 * width, top + (i * 131 + 37) % 760 / 760 * height, 0.8 + i % 3 * 0.35, '#dbe6ff')
  }
  c.globalAlpha = 1
}

export function drawSky(p: Paint, page: Sky) {
  const { c, scene, width } = p
  night(p)
  label(c, census(scene), rect(24, 12, width - 48, 26), strong, 17, soft)
  if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다', rect(width / 2, 12, width / 2 - 24, 26), plain, 15, soft, 'right')
  if (!page.systems.length) label(c, scene.flows === null ? '흐름 미확인' : '흐름이 없습니다', rect(20, page.start + 4, width - 40, 40), strong, 24, white, 'center')
  for (const system of page.systems) {
    const { route: { flow }, heart, rx, ry, moons } = system
    if (!inView(p, rect(heart.x - rx, heart.y - ry - 10, 2 * rx, 2 * ry + 20))) continue
    if (moons.length) {
      c.save()
      c.globalAlpha = p.light.flow(flow.id) ? 0.42 : 0.12
      c.strokeStyle = flow.on ? oklch([0.7, 0.13, hueOf(flow.tint)]) : '#8d96a6'
      c.lineWidth = 1.3
      if (!flow.on) c.setLineDash([2, 7])
      arc(c, system, 0, 2 * Math.PI)
      c.restore()
    }
    for (const moon of moons) tail(p, system, moon, page.peak)
    core(p, system, page.peak)
    for (const moon of moons) {
      const { keeper, receiver } = moon.stop
      c.save()
      c.globalAlpha = (keeper ? p.light.keeper(keeper.name) : p.light.flow(flow.id)) ? 1 : 0.26
      moonOf(p, system, moon)
      c.restore()
      if (p.arriving.some(a => a.flow === flow.id && a.end === receiver.end.key)) {
        const [from, to] = moon.way
        spark(c, onOrbit(system, from + (to - from) * p.progress), 15, huesOf(flow.tint))
      }
    }
  }
  for (const r of page.edge) if (inView(p, r)) {
    const { keeper } = r, x = r.x + r.width / 2, awake = isPresent(keeper)
    c.save()
    dim(p, r, 0.26)
    disk(c, x, r.y + 24, 20, awake ? sky : '#5a6374')
    portrait(p, keeper.name, x, r.y + 24, 18, disc, white)
    if (keeper.backlog !== 0) label(c, numberOf(keeper.backlog), rect(x + 24, r.y + 13, r.width / 2 - 25, 22), strong, 15, white, 'left', 'figure')
    label(c, keeper.name, rect(r.x + 3, r.y + 48, r.width - 6, 19), plain, 13, soft, 'center', 'name')
    c.restore()
  }
  for (const r of page.regions) if (r.kind === 'ask' && inView(p, r)) {
    c.save()
    dim(p, r, 0.4)
    question(p, r, r.ask)
    c.restore()
  }
}
