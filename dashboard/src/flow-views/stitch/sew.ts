import { flowCount, flowTitle, activity, census, disk, inView, label, numberOf, rect } from '../kit/canvas-words'
import type { Paint } from '../kit/canvas'
import { alongTrail, limbsOf, trafficOf, trailTo, type Garland, type Hanging } from '../kit/garland'
import type { Point } from '../kit/rail'
import { sourceName } from '../kit/routes'
import { randomOf } from '../kit/seeds'
import type { Box } from '../look'
import { isPresent, type SceneAsk } from '../scene'
import { button, cotton, felt, floss, ivory, navy, numberPatch, plain, type Cloth } from './materials'
import { piecesOf, type Piece } from './pieces'
import type { Quilt } from './plan'

type Pen = CanvasRenderingContext2D

const cornersOf = ({ x, y, width, height }: Box): Point[] =>
  [{ x, y }, { x: x + width, y }, { x: x + width, y: y + height }, { x, y: y + height }]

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

function spool(p: Paint, vine: Garland) {
  const { c } = p, { flow, number } = vine.route, { source: { x, y, width, height }, heart, continued } = vine
  const w = continued ? 76 : number === 1 ? 180 : 124, h = continued ? 44 : number === 1 ? 118 : 82
  const left = heart.x - w / 2, top = heart.y - h / 2
  const dye = flow.on ? floss[flow.tint] ?? ivory : '#b4a396'
  if (!continued) label(c, flowTitle(flow), rect(x + 8, y + 8, width - 16, top - y - 15), plain, number === 1 ? 19 : 16, ivory, 'center', 'two')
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
  if (continued) {
    label(c, flowTitle(flow), rect(x + 4, top + h + 7, width - 8, 20), plain, 13, ivory, 'center')
    return
  }
  numberPatch(c, flowCount(flow), rect(left + 5, top + 6, w - 10, h - 10), ivory)
  label(c, sourceName(vine.route), rect(x + 8, top + h + 9, width - 16, y + height - top - h - 14), plain, 13, ivory, 'center')
}

/** One thick thread, laid in slow turns. It is as thick as all that still goes along it. */
function thread(p: Paint, vine: Garland, peak: number) {
  const { c } = p, { flow } = vine.route, limbs = limbsOf(vine)
  const dye = flow.on ? floss[flow.tint] ?? ivory : '#a897a7'
  const lit = ({ stop }: Hanging) => p.light.line(flow.id, stop.receiver.end.keepers)
  const wide = (n: number) => 2.6 + 7.4 * Math.sqrt(Math.min(1, n / peak))
  const parts = limbs.flatMap(({ place, stem, ahead, branch }) => [
    { way: stem, traffic: trafficOf(flow, ahead), bright: ahead.some(lit), size: wide(ahead.reduce((n, { stop }) => n + (stop.receiver.delivered ?? 0), 0)) },
    { way: [...branch, hoopOf(place, vine.heading)], traffic: trafficOf(flow, [place]), bright: lit(place), size: wide(place.stop.receiver.delivered ?? 0) },
  ])
  const run = (ways: typeof parts, colour: string, size: (n: number) => number, drop: number) => {
    c.strokeStyle = colour
    for (const { way, bright, size: n } of ways) {
      c.globalAlpha = bright ? 1 : 0.22
      c.lineWidth = size(n)
      c.beginPath()
      for (const [i, { x, y }] of way.entries()) { if (i) c.lineTo(x, y + drop); else c.moveTo(x, y + drop) }
      c.stroke()
    }
  }
  c.save()
  c.lineCap = c.lineJoin = 'round'
  for (const [ways, dash] of [[parts.filter(part => part.traffic !== 'broken'), []], [parts.filter(part => part.traffic === 'broken'), [2, 9]]] as const) {
    c.setLineDash([...dash])
    run(ways, '#0a040b8c', n => n + 2.5, 2.5)
    run(ways, dye, n => n, 0)
  }
  // Two plies, wound round each other, where something came. A bare thread has one.
  c.lineCap = 'butt'
  c.setLineDash([3, 8])
  run(parts.filter(part => part.traffic === 'full'), '#fff6dc66', n => n * 0.5, 0)
  c.setLineDash([])
  for (const { place } of limbs) {
    const { port, stop: { receiver } } = place, x = port.x + 12, y = port.y + 12
    c.globalAlpha = lit(place) ? 1 : 0.22
    if (receiver.waiting && receiver.waiting.count > 0) {
      const at = alongTrail(trailTo(vine, place), 0.77)
      button(c, at.x, at.y, 8, receiver.waiting.takenBy?.length ? '#478c81' : '#ee5543')
    }
    if (p.arriving.some(v => v.flow === flow.id && v.end === receiver.end.key)) {
      const at = alongTrail(trailTo(vine, place), p.progress)
      disk(c, at.x, at.y, 5.5, ivory)
    }
    disk(c, x, y, 7, navy)
    disk(c, x, y, 5, dye)
    if (flow.canChange) disk(c, x, y, 2.5, navy)
  }
  c.restore()
}

/** Where the hoop is: beside the thread, with room for a number on the far side. */
function hoopOf({ stop: { keeper }, port, width, centre, large }: Hanging, heading: 1 | -1): Point {
  const beside = large ? 60 : keeper && keeper.backlog !== 0 ? 47 : width / 2 - 8
  return { x: port.x + 12 + heading * beside, y: centre.y }
}

/** Its own piece of silk, cut by hand: no corner is quite square. */
function slip(box: Box, name: string): Point[] {
  const rnd = randomOf('slip.' + name), { x, y, width, height } = box, off = (most: number) => rnd() * most
  return [{ x: x + off(9), y: y + off(6) }, { x: x + width - off(9), y: y + off(6) },
    { x: x + width - off(9), y: y + height - off(6) }, { x: x + off(9), y: y + height - off(6) }]
}

function patch(p: Paint, place: Hanging, heading: 1 | -1, cloth: Cloth) {
  const { c } = p, { x, y, width, height, port, stop: { keeper, receiver } } = place, at = hoopOf(place, heading)
  if (!keeper) {
    button(c, at.x, at.y - 6, 24, '#d99a3f')
    label(c, receiver.end.title, rect(x + 8, y + height - 44, width - 16, 18), plain, 15, ivory, 'center')
    label(c, numberOf(receiver.delivered) + '건', rect(x + 8, y + height - 26, width - 16, 17), plain, 13, ivory, 'center', 'figure')
    return
  }
  const waiting = keeper.backlog, wide = place.large, present = isPresent(keeper)
  const r = wide ? 42 : waiting !== 0 ? 29 : present ? 38 : 26
  cloth.hoop(p, keeper.name, at.x, at.y, r, present)
  if (waiting !== 0) {
    const from = at.x + heading * (r + 5), room = heading === 1 ? x + width - 9 - from : from - x - 9
    numberPatch(c, numberOf(waiting), rect(heading === 1 ? from : from - room, at.y - (wide ? 36 : 20), room, wide ? 72 : 40), floss[port.flow.tint] ?? ivory)
  }
  label(c, keeper.name, rect(x + 10, y + height - 32, width - 20, 20), plain, 15, ivory, 'center', 'name')
  if (present) label(c, activity(keeper, p.unix), rect(x + 28, y + 8, width - 56, 18), plain, 13, ivory, 'center')
}

export function sewing(cloth: Cloth) {
  let sewn: readonly Garland[] | null = null, known = '', pieces: readonly Piece[] = []
  return (p: Paint, quilt: Quilt) => {
    const { c, width, top: scroll, scene } = p
    if (quilt.vines !== sewn) {
      sewn = quilt.vines
      const things = [...quilt.vines.flatMap(vine => [vine.source, ...vine.places]), ...quilt.hem]
        .map(({ x, y, width: w, height: h }) => rect(x - 6, y - 6, w + 12, h + 12))
      const ground = rect(0, quilt.head, width, quilt.height - quilt.head), shape = JSON.stringify([ground, things])
      if (shape !== known) { known = shape; pieces = piecesOf(ground, things) }
    }
    for (const { points, dye, open } of pieces) {
      const ys = points.map(q => q.y), y = Math.min(...ys)
      if (inView(p, rect(0, y, width, Math.max(...ys) - y))) cloth.piece(c, points, dye, open ? 'silk' : 'cotton')
    }
    if (scroll < quilt.head) {
      cloth.piece(c, cornersOf(rect(0, 0, width, quilt.head)), '#8f2b3d', 'silk')
      cloth.piece(c, [{ x: 0, y: 0 }, { x: 186, y: 0 }, { x: 174, y: quilt.head }, { x: 0, y: quilt.head }], '#1b5956', 'silk')
      label(c, '조각보', rect(7, 6, 160, 41), felt, 35, ivory, 'center')
      label(c, census(scene), rect(8, 48, 158, 24), plain, 15, ivory, 'center')
      if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다', rect(204, 10, width - 240, 60), plain, 21, ivory)
    }
    for (const r of quilt.regions) if (r.kind === 'ask' && inView(p, r)) top(p, r, r.ask, cloth)
    const peak = Math.max(1, ...quilt.routes.lines.map(({ flow }) => flow.delivered ?? 0))
    for (const vine of quilt.vines) {
      if (!inView(p, vine)) continue
      const { flow } = vine.route, dye = flow.on ? cotton[flow.tint % cotton.length] ?? navy : '#4a4248'
      cloth.piece(c, slip(vine.source, flow.id), dye, 'silk')
      for (const place of vine.places) cloth.piece(c, slip(place, flow.id + place.port.end), dye, 'silk')
      thread(p, vine, peak)
      c.save()
      c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.39
      spool(p, vine)
      c.restore()
      for (const place of vine.places) {
        const k = place.stop.keeper
        c.save()
        c.globalAlpha = (k ? p.light.keeper(k.name) : p.light.flow(flow.id)) ? 1 : 0.36
        patch(p, place, vine.heading, cloth)
        c.restore()
      }
    }
    for (const r of quilt.hem) if (inView(p, r)) {
      c.save()
      c.globalAlpha = p.light.keeper(r.keeper.name) ? 1 : 0.38
      const x = r.x + r.width / 2
      cloth.hoop(p, r.keeper.name, x, r.y + 34, 24, isPresent(r.keeper))
      if (r.keeper.backlog !== 0) label(c, numberOf(r.keeper.backlog), rect(x + 26, r.y + 22, r.width / 2 - 28, 24), plain, 17, ivory, 'left', 'figure')
      label(c, r.keeper.name, rect(r.x + 4, r.y + 64, r.width - 8, 20), plain, 13, ivory, 'center', 'name')
      c.restore()
    }
    if (!quilt.vines.length) {
      const line = scene.flows === null ? '흐름 미확인' : '흐름이 없습니다'
      label(c, line, rect(10, quilt.head + 14, width - 20, 46), felt, 29, { fill: ivory, outline: navy }, 'center')
    }
  }
}
