import type { Paint } from '../kit/canvas'
import { activity, census, dim, disk, flowCount, flowTitle, font, inView, label, numberOf, portrait, rect } from '../kit/canvas-words'
import { alongTrail, carriedBy, trafficOf } from '../kit/garland'
import { needsQueueSpace } from '../kit/places'
import { bend, between, type Point } from '../kit/rail'
import type { Box } from '../look'
import { isGone, isPresent, type SceneAsk } from '../scene'
import type { Desk, Seat, Sheet, Strip } from './plan'

type Pen = CanvasRenderingContext2D
const plain = font('look-cloud-text, sans-serif', 500), strong = font('look-cloud-text, sans-serif', 700)
const ink = '#1f2a3d', soft = '#475569', white = '#ffffff', desk = '#f8faff', grey = '#8b96a8', busy = '#c5221f', blue = '#1a56c4'
const onLight = '#2b2000'
/** The paper of a flow, and the ink that can be read on it. */
const papers: readonly (readonly [paper: string, ink: string])[] = [
  ['#2f6fe8', white], ['#d93f32', white], ['#f9bf33', onLight], ['#23854a', white],
  ['#8350d0', white], ['#f29a3b', onLight], ['#0d7f8a', white], ['#cf3a76', white],
  ['#62b8f2', onLight], ['#a9cb4d', onLight], ['#4b57c9', white], ['#f79a88', onLight],
  ['#8f5e35', white], ['#566b88', white], ['#67d0a9', onLight], ['#9f3f8a', white],
]
const paperOf = ({ flow }: Sheet['route']): readonly [string, string] => flow.on ? papers[flow.tint] ?? [blue, white] : [grey, ink]

/** The same shape under it, a little lower each time and too faint to have an edge: paper that lies above the desk.
 * A faint sheet has none, or it would be seen through the sheet. */
function lifted(c: Pen, shape: () => void, high = 1, times = 9) {
  if (c.globalAlpha < 1) return
  c.save()
  c.fillStyle = c.strokeStyle = '#23324f0b'
  for (let i = 0; i < times; i++) {
    c.translate(0, high)
    shape()
  }
  c.restore()
}

function filled(c: Pen, corners: readonly (readonly [number, number])[], fill: string | null) {
  c.beginPath()
  for (const [x, y] of corners) c.lineTo(x, y)
  c.closePath()
  if (fill !== null) c.fillStyle = fill
  c.fill()
}

function widthOf(strip: Strip, peak: number) {
  const most = Math.min(54, strip.room), least = 5
  return least + (most - least) * Math.sqrt(Math.min(1, (strip.stop.receiver.delivered ?? 0) / peak))
}

/** The points a plane passes on its way along a strip. */
const wayOf = ({ from, level, to }: Strip): Point[] =>
  [...Array.from({ length: 33 }, (_, i) => between(from, level, i / 32)), to]

function ribbon(p: Paint, { route }: Sheet, strip: Strip, peak: number) {
  const { c } = p, { flow } = route, { from, level, to } = strip
  const [paper] = paperOf(route), traffic = trafficOf(flow, [strip]), full = traffic === 'full'
  const wide = full ? widthOf(strip, peak) : traffic === 'bare' ? 9 : 6, tip = Math.min(18, 7 + wide * 0.3)
  c.save()
  c.globalAlpha = p.light.line(flow.id, strip.stop.receiver.end.keepers) ? 1 : 0.14
  const run = () => {
    c.beginPath()
    c.moveTo(from.x - 2, from.y)
    bend(c, from, level)
    c.lineTo(to.x - tip + 1, to.y)
    c.stroke()
  }
  c.lineWidth = wide
  c.setLineDash(traffic === 'broken' ? [15, 9] : [])
  lifted(c, run)
  c.strokeStyle = paper
  run()
  if (traffic === 'bare') {
    // Nothing came: only the rims are coloured, or it would look like a strip that carried a little.
    c.globalAlpha = 1
    c.strokeStyle = desk
    c.lineWidth = wide - 4
    run()
    c.globalAlpha = p.light.line(flow.id, strip.stop.receiver.end.keepers) ? 1 : 0.14
  } else if (full && wide > 8) {
    c.translate(0, 1 - wide / 2)
    c.strokeStyle = '#ffffff80'
    c.lineWidth = 1.5
    run()
    c.translate(0, wide / 2 - 1)
  }
  const half = Math.max(6, wide / 2 + 1), head = [[to.x - tip, to.y - half], [to.x, to.y], [to.x - tip, to.y + half]] as const
  filled(c, head, flow.canChange ? paper : grey)
  filled(c, head, '#0b1a3a45')
  c.restore()
}

/** A paper plane, for what arrives while somebody looks. */
function plane(c: Pen, at: Point, ahead: Point) {
  c.save()
  c.translate(at.x, at.y)
  c.rotate(Math.atan2(ahead.y - at.y, ahead.x - at.x) + 0.32)
  lifted(c, () => filled(c, [[-24, 2], [24, -12], [2, 16], [-5, 6]], null))
  filled(c, [[-24, 2], [24, -12], [-5, 6]], white)
  filled(c, [[24, -12], [-5, 6], [-8, 17]], '#8db4fb')
  filled(c, [[24, -12], [2, 16], [-5, 6]], '#dce8fe')
  c.restore()
}

function tag(p: Paint, { route, tag: room, title }: Sheet, peak: number) {
  const { c } = p, { flow } = route, [paper, on] = paperOf(route)
  const least = 40, height = least + (room.height - least) * Math.sqrt(Math.min(1, carriedBy(flow) / peak))
  const { x, width } = room, y = room.y + (room.height - height) / 2, right = x + width, end = y + height
  const cut = [[x, y], [right, y], [right, end], [x, end], [x + 16, y + height / 2]] as const
  c.save()
  c.globalAlpha = p.light.flow(flow.id) ? 1 : 0.2
  lifted(c, () => filled(c, cut, null))
  filled(c, cut, paper)
  filled(c, [[right - 24, y], [right, y], [right, end], [right - 24, end]], '#0b1a3a30')
  label(c, flowCount(flow), rect(x + 32, y + 2, width - 64, height - 4), strong, Math.min(38, height * 0.52), on, 'left', 'figure')
  label(c, flowTitle(flow), rect(x, y - title.height - 5, width, title.height), strong, 17, { fill: ink, outline: '#f4f8ff' })
  c.restore()
}

function face(p: Paint, seat: Seat) {
  const { c } = p, { stop: { keeper, receiver, transfer }, centre: { x, y }, radius, label: words } = seat
  const middle = words.y + words.height / 2
  if (!keeper) {
    // A slip: a group, a Keeper whose face stands further up, or an address that is no Keeper.
    const w = Math.min(34, radius), slip = [[x - w, y - w * 0.72], [x + w - 11, y - w * 0.72], [x + w, y - w * 0.72 + 11], [x + w, y + w * 0.72], [x - w, y + w * 0.72]] as const
    lifted(c, () => filled(c, slip, null))
    filled(c, slip, white)
    filled(c, [[x + w - 11, y - w * 0.72], [x + w, y - w * 0.72 + 11], [x + w - 11, y - w * 0.72 + 11]], '#dfe9fb')
    const sign = transfer !== null ? '↗' + transfer : receiver.end.kind === 'group' ? '그룹' : isGone(receiver.end) ? '없음' : '선'
    label(c, sign, rect(x - w + 3, y - 14, 2 * w - 6, 28), strong, 17, soft, 'center')
    label(c, receiver.end.title, rect(words.x, middle - 20, words.width, 21), strong, 15, ink, 'left', 'name')
    label(c, numberOf(receiver.delivered) + '건', rect(words.x, middle + 1, words.width, 18), plain, 14, soft, 'left', 'figure')
    return
  }
  const awake = isPresent(keeper), near = p.light.near === keeper.name, r = awake || near ? radius : radius * 0.8
  lifted(c, () => { c.beginPath(); c.arc(x, y, r, 0, 2 * Math.PI); c.fill() })
  disk(c, x, y, r, near ? blue : white)
  c.save()
  if (!awake && !near) c.globalAlpha *= 0.72
  portrait(p, keeper.name, x, y, r - 5, '#e8f0fe', blue)
  c.restore()
  const many = needsQueueSpace(keeper), size = Math.min(40, words.height * 0.5)
  if (keeper.backlog === 0) {
    label(c, keeper.name, rect(words.x, middle - (awake ? 20 : 11), words.width, 22), strong, 15, ink, 'left', 'name')
    if (awake) label(c, activity(keeper, p.unix), rect(words.x, middle + 2, words.width, 18), plain, 14, soft)
    return
  }
  const count = numberOf(keeper.backlog)
  label(c, count, rect(words.x, middle - size + 6, words.width, size), strong, size, many ? busy : ink, 'left', 'figure')
  c.font = strong(size)
  const taken = Math.min(words.width, c.measureText(count).width) + 9
  if (awake) label(c, activity(keeper, p.unix), rect(words.x + taken, middle - size / 2 + 2, words.width - taken, 18), plain, 13, soft)
  label(c, keeper.name, rect(words.x, middle + 7, words.width, 20), plain, 15, ink, 'left', 'name')
}

/** A note somebody put down. Every second one lies the other way. */
function note(p: Paint, box: Box, ask: SceneAsk) {
  const { c } = p, { width, height } = box, fold = 22
  c.save()
  c.translate(box.x + width / 2, box.y + height / 2)
  c.rotate(Math.round(box.x + box.y) % 2 ? 0.011 : -0.014)
  c.translate(-width / 2, -height / 2)
  const sheet = [[0, 0], [width, 0], [width, height - fold], [width - fold, height], [0, height]] as const
  lifted(c, () => filled(c, sheet, null), 1.3)
  filled(c, sheet, white)
  filled(c, [[width, height - fold], [width - fold, height], [width - fold, height - fold]], '#cfe0fc')
  portrait(p, ask.keeper, 34, height / 2, 21, '#e8f0fe', blue)
  label(c, ask.keeper + (ask.canAnswer ? '' : ' · 읽기 전용'), rect(65, 7, width - 82, 18), plain, 13, soft)
  label(c, ask.text, rect(65, 25, width - 65 - fold, height - 30), strong, 17, ink, 'left', 'two')
  c.restore()
}

/** The sun and two hills, cut from paper as well. They stand for nothing. */
function scenery(p: Paint, page: Desk) {
  const { c, width } = p, foot = page.height
  const round = (x: number, y: number, r: number, fill: string) => {
    lifted(c, () => { c.beginPath(); c.arc(x, y, r, 0, 2 * Math.PI); c.fill() }, 1.2)
    disk(c, x, y, r, fill)
  }
  if (p.top < 160) {
    round(width - 38, 4, 124, '#fff7e0')
    round(width - 22, -10, 80, '#ffe9a8')
  }
  const hill = (high: number, swing: number, phase: number, fill: string) => {
    const line = () => {
      c.beginPath()
      c.moveTo(0, foot)
      for (let x = 0; x <= width + 12; x += 12) c.lineTo(x, foot - high - swing * Math.sin(x / width * 5.2 + phase))
      c.lineTo(width, foot)
      c.closePath()
      c.fill()
    }
    lifted(c, line, -1.8, 5)
    c.fillStyle = fill
    line()
  }
  hill(92, 28, 0.6, '#ebf2fe')
  hill(40, 16, 2.7, '#d7e5fd')
}

export function drawDesk(p: Paint, page: Desk) {
  const { c, scene, width, height, top } = p
  c.fillStyle = desk
  c.fillRect(0, top, width, height)
  scenery(p, page)
  label(c, census(scene), rect(page.census.x, page.census.y + 4, page.census.width, 28), strong, 20, ink)
  if (!scene.asks?.length) label(c, scene.asks === null ? '질문 미확인' : '열린 질문이 없습니다',
    rect(page.census.x, page.census.y + 34, page.census.width, 20), plain, 14, soft)
  if (!page.sheets.length) label(c, scene.flows === null ? '흐름 미확인' : '흐름이 없습니다',
    rect(20, page.start + 4, width - 40, 40), strong, 24, ink, 'center')
  const passes = ({ from, to }: Strip) => Math.max(from.y, to.y) > top - 60 && Math.min(from.y, to.y) < top + height + 60
  // The faint ones first, so that none of them lies on one that is lit. The first flow lies on top of the later ones.
  const all = [...page.sheets].reverse().flatMap(sheet => sheet.strips.filter(passes).map(strip => ({ sheet, strip })))
  const isLit = ({ sheet, strip }: typeof all[number]) => p.light.line(sheet.route.flow.id, strip.stop.receiver.end.keepers)
  for (const { sheet, strip } of [...all.filter(one => !isLit(one)), ...all.filter(isLit)]) ribbon(p, sheet, strip, page.peak)
  for (const sheet of page.sheets) if (inView(p, { ...sheet.tag, y: sheet.title.y, height: sheet.tag.height + 40 })) tag(p, sheet, page.peak)
  for (const seat of page.seats) if (inView(p, seat)) {
    const { keeper } = seat.stop
    c.save()
    c.globalAlpha = (keeper ? p.light.keeper(keeper.name) : p.light.flow(seat.route.flow.id)) ? 1 : 0.24
    face(p, seat)
    c.restore()
  }
  for (const { sheet, strip } of all) for (const { flow, end } of p.arriving) {
    if (flow !== sheet.route.flow.id || end !== strip.stop.receiver.end.key) continue
    const way = wayOf(strip)
    plane(c, alongTrail(way, p.progress), alongTrail(way, Math.min(1, p.progress + 0.02)))
  }
  for (const r of page.edge) if (inView(p, r)) {
    const { keeper } = r, awake = isPresent(keeper)
    c.save()
    dim(p, r, 0.24)
    disk(c, r.x + 24, r.y + 28, 21, white)
    portrait(p, keeper.name, r.x + 24, r.y + 28, 18, '#e8f0fe', blue)
    const said = keeper.backlog !== 0 ? '대기 ' + numberOf(keeper.backlog) : awake ? activity(keeper, p.unix) : ''
    label(c, keeper.name, rect(r.x + 51, r.y + (said ? 10 : 18), r.width - 55, 20), strong, 14, ink, 'left', 'name')
    label(c, said, rect(r.x + 51, r.y + 30, r.width - 55, 18), plain, 13, soft)
    c.restore()
  }
  for (const r of page.regions) if (r.kind === 'ask' && inView(p, r)) {
    c.save()
    dim(p, r, 0.4)
    note(p, r, r.ask)
    c.restore()
  }
}
