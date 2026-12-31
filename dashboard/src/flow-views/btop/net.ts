/** Draws what lies between the flows and the Keepers: threads of light, the small graphs, the work that waits before a face. */

import type { Candle } from '../candle'
import type { Lighting } from '../kit/lighting'
import { randomOf } from '../kit/seeds'
import type { FlowRow } from './flow-rows'
import { drawTurns } from './panels'
import type { SceneKeeper } from '../scene'
import { shade } from './colours'
import { DIM, type ShareOf } from './lit'
import type { Plan, Seat } from './plan'
import { alongAt, spillsOf, type Point, type Shows, type Stub, type Thread } from './streams'

/** A lamp that is there, and out. */
const OUT = 'rgb(84,74,68)'

type Marks = OffscreenCanvasRenderingContext2D
/** Marks of light on all threads of the busiest flow. */
const BEADS = 150
const BEAD_PX = 6
const MOST_WAITING = 24
/** Where there is room for one row of them. */
const MOST_THIN = 7
/** A lane over a row has words above it and below it. */
const TOP_HIGH = 9

function trace(o: Marks, points: readonly Point[]): void {
  o.beginPath()
  for (const [i, [x, y]] of points.entries()) if (i === 0) o.moveTo(x, y); else o.lineTo(x, y)
}

/** Nothing runs here now: a line of dots. */
function dotted(o: Marks, points: readonly Point[], colour: string, alpha: number): void {
  o.globalAlpha = alpha
  o.fillStyle = colour
  let next = 0
  for (const [x, y, along] of points) if (along >= next) { o.fillRect(Math.round(x) - 1, Math.round(y) - 1, 2, 2); next = along + 7 }
  o.globalAlpha = 1
}

/** The light comes this far and is torn off, white where it broke. */
function drawBroken(o: Marks, points: readonly Point[], tint: number, alpha: number): void {
  const [x0] = points[0] ?? [0], [x1, y1] = points.at(-1) ?? [0, 0], run = o.createLinearGradient(x0, 0, Math.max(x0 + 1, x1), 0)
  run.addColorStop(0, shade(tint, 0.2, 0)); run.addColorStop(0.3, shade(tint, 0.5, alpha)); run.addColorStop(0.72, shade(tint, 0.8, alpha)); run.addColorStop(1, `rgba(255,74,52,${alpha})`)
  o.strokeStyle = run
  o.lineWidth = 1.8
  trace(o, points)
  o.stroke()
  o.fillStyle = `rgba(255,226,206,${alpha})`
  o.fillRect(x1 - 1, y1 - 1.5, 4, 3)
}

function drawThread(o: Marks, t: Thread, per: number, beadLoad: number, alpha: number, index: number, whole: boolean): void {
  const ends = whole ? t.until : null
  const a = (t.load === null ? 0.62 : 0.32 + 0.6 * Math.min(1, t.load / per)) * alpha, x0 = t.points[0]?.[0] ?? 0, x1 = Math.max(x0 + 30, ends ?? t.points.at(-1)?.[0] ?? 0)
  const y0 = t.points[0]?.[1] ?? 0, down = Math.max(30, (t.points.at(-1)?.[1] ?? 0) - y0)
  // To the sleepers the light runs down and then back under the rows.
  const back = (t.points.at(-1)?.[0] ?? 0) < x0, run = back ? o.createLinearGradient(0, y0, 0, y0 + down) : o.createLinearGradient(x0, 0, x1, 0)
  run.addColorStop(0, shade(t.tint, 0.2, 0))
  run.addColorStop(Math.min(0.5, 26 / (back ? down : x1 - x0)), shade(t.tint, 0.34, a))
  if (ends !== null) { run.addColorStop(Math.max(0.55, Math.min(0.96, (ends - 50 - x0) / (x1 - x0))), shade(t.tint, 0.5, a)); run.addColorStop(1, shade(t.tint, 0.54, 0)) } else run.addColorStop(1, shade(t.tint, 0.54, a))
  o.strokeStyle = run
  o.lineWidth = 1.6
  // Where nobody could read what came, or the flow is off, the light has gaps.
  if (t.traffic === 'broken') o.setLineDash([7, 6])
  trace(o, ends === null ? t.points : t.points.filter(([x]) => x <= ends))
  o.stroke()
  o.setLineDash([])
  // An unmeasured connection has no beads. A known zero has its own dotted line.
  if (t.load === null || t.traffic === 'broken') return
  const random = randomOf(`${t.flow}>${t.keeper}#${index}`), beads = Math.max(1, Math.round(t.load / beadLoad))
  o.lineWidth = 2.2
  for (let i = 0; i < beads; i++) {
    const along = (i + 0.15 + 0.7 * random()) / beads * (t.length - 30) + 14, fade = Math.min(1, along / 60)
    const a0 = alongAt(t.points, along), a1 = alongAt(t.points, along + BEAD_PX * (0.7 + random() * 0.8))
    if (ends !== null && a1.x > ends - 24) break
    o.strokeStyle = shade(t.tint, 0.72 + 0.2 * random(), alpha * fade)
    o.beginPath(); o.moveTo(a0.x, a0.y); o.lineTo(a1.x, a1.y); o.stroke()
  }
}

/** Rows that wait where a line ends: one mark for each, against the face. */
function drawWaiting(o: Marks, threads: readonly Thread[], alpha: number): void {
  const middle = threads[threads.length >> 1]
  if (middle === undefined || middle.waiting === 0 || middle.shows !== 'light' || middle.until !== null) return
  const { taken } = middle, thin = middle.from === 'top' || middle.crowded, n = Math.min(thin ? MOST_THIN : MOST_WAITING, middle.waiting), rows = n > 4 && !thin ? 3 : 1, high = rows > 1 ? 7 : middle.from === 'top' ? TOP_HIGH : Math.max(11, Math.min(34, threads.length * 5))
  const end = alongAt(middle.points, Math.max(0, middle.length - (middle.from === 'top' ? 34 : 0)))
  const y = middle.from === 'top' ? end.y : threads.reduce((sum, t) => sum + (t.points.at(-1)?.[1] ?? 0), 0) / threads.length
  const right = middle.from === 'left' ? middle.face.x - middle.face.r - 7 : end.x
  o.globalAlpha = alpha
  o.fillStyle = shade(middle.tint, 0.96)
  const columns = Math.ceil(n / rows)
  for (let i = 0; i < n; i++) {
    // What a running turn has taken goes in: the marks narrow towards the face. What nobody took stands before it like a wall.
    const column = Math.floor(i / rows), part = taken ? 0.34 + 0.66 * (column + 1) / columns : 1, middleOf = (rows / 2 - (i % rows) - 0.5) * (high + 1) * part
    o.globalAlpha = alpha * (taken ? 0.62 : 1)
    o.fillRect(Math.round(right) - 3 - column * 5, Math.round(y + middleOf - high * part / 2), 3, Math.max(2, Math.round(high * part)))
  }
  o.globalAlpha = 1
}

function drawGraph(o: Marks, row: FlowRow, share: ShareOf): void {
  const { flow, graph: { x, step }, h } = row
  if (flow.day === null) return
  const high = Math.min(h > 90 ? h * 0.78 : 84, h - (h > 50 ? 16 : 8)), foot = Math.round(row.y + h / 2 + high / 2), rows = Math.max(2, Math.floor(high / step)), size = step === 3 ? 2 : 1.4
  const top = Math.max(1, ...flow.day.map((n) => n ?? 0))
  for (const [slot, n] of flow.day.entries()) {
    if (n === null) continue
    const left = Math.round(x) + slot * step, dots = n === 0 ? 0 : Math.max(1, Math.round(n / top * rows)), lit = Math.round(dots * share(flow.id, slot))
    o.globalAlpha = share(flow.id, slot) > 0 ? 1 : DIM
    o.fillStyle = flow.on ? shade(flow.tint, 0.2) : 'rgb(48,42,39)'
    o.fillRect(left, foot - size, size, size)
    for (let j = 0; j < dots; j++) {
      o.globalAlpha = j < lit ? 1 : DIM
      o.fillStyle = !flow.on ? OUT : shade(flow.tint, 0.16 + 0.72 * Math.min(1, (j + 1) / Math.max(dots, rows * 0.55)) ** 1.1)
      o.fillRect(left, foot - (j + 1) * step, size, size)
    }
  }
  o.globalAlpha = 1
}

/** A free place among the gauges: its lamps are there, and out. */
function drawFree(o: Marks, seat: Pick<Seat, 'x' | 'y' | 'w' | 'h'>, face: number): void {
  const cy = seat.y + seat.h / 2, r = face / 2 - 2, lamps = Math.round(r * 0.9)
  o.fillStyle = 'rgb(38,32,30)'
  for (let i = 0; i < lamps; i++) { const a = i / lamps * Math.PI * 2; o.fillRect(seat.x + face / 2 + Math.cos(a) * r - 1, cy + Math.sin(a) * r - 1, 2, 2) }
  for (let x = seat.x + face + 10; x < seat.x + seat.w - 6; x += 4) o.fillRect(Math.round(x), Math.round(cy + seat.h * 0.2), 3, 2)
}

const LOCK = ['.###.', '#...#', '#...#', '#####', '#####', '##.##', '#####']
/** Somebody else: the flow is theirs. */
const PERSON = ['..###..', '..###..', '..###..', '.......', '.#####.', '#######']

/** `y` is its middle. */
function drawSign(o: Marks, sign: readonly string[], x: number, y: number, step: number): void {
  for (const [j, line] of sign.entries()) for (const [i, dot] of [...line].entries()) if (dot === '#') o.fillRect(x + i * step, y + (j - sign.length / 2) * step, step - 0.4, step - 0.4)
}

/** Where the light leaves a row, a hand can take a line: a socket. A lock closes the flow of somebody else, and one that is switched off has no light in it. */
function drawSocket(o: Marks, row: FlowRow, x: number, alpha: number): void {
  const { flow } = row, y = Math.round(row.y + row.h / 2)
  o.globalAlpha = alpha
  if (!flow.canChange) {
    o.fillStyle = shade(flow.tint, 0.9)
    drawSign(o, LOCK, x, y, 2)
  } else {
    const dots = Math.max(3, Math.min(17, Math.round(row.h * 0.6 / 4)))
    for (let i = 0; i < dots; i++) for (const side of [0, 1]) { o.fillStyle = flow.on ? shade(flow.tint, side === 0 ? 0.62 : 0.94) : OUT; o.fillRect(x + side * 4, y + Math.round((i - dots / 2) * 4), 3, 3) }
  }
  if (flow.owner === 'other') { o.fillStyle = flow.on ? shade(flow.tint, 0.86) : OUT; drawSign(o, PERSON, row.x - 15, y, 1.7) }
  o.globalAlpha = 1
}

/** How a line is drawn now. One that does not show comes out when its flow or its Keeper is pointed at, and then it
 * says of the day what the others say. */
export function drawnAs(t: Pick<Thread, 'shows' | 'traffic'>, lit: boolean, whole: boolean): Shows {
  if (t.shows === 'nothing') return !lit || whole ? 'nothing' : t.traffic === 'bare' ? 'dots' : 'light'
  return t.shows === 'dots' && !lit ? 'nothing' : t.shows
}

/** Where the lines are torn now. One that comes out can be torn itself, and then its flow has no short line. */
export const tornIn = ({ lost, threads }: Pick<Plan, 'lost' | 'threads'>, shine: Lighting) =>
  spillsOf(lost, threads, t => drawnAs(t, shine.line(t.flow, [t.keeper]), shine.whole) === 'light')

export function drawNet(o: Marks, plan: Plan, stubs: readonly Stub[], shine: Lighting, share: ShareOf, keepers: ReadonlyMap<string, SceneKeeper>, candle: (keeper: string) => Candle | null): void {
  const totals = new Map<string, number>()
  for (const t of plan.threads) if (t.load !== null) totals.set(t.flow, (totals.get(t.flow) ?? 0) + t.load)
  const most = Math.max(1, ...totals.values()), groups = new Map<string, Thread[]>()
  for (const t of plan.threads) { const key = `${t.flow} ${t.end} ${t.keeper}`, group = groups.get(key); if (group === undefined) groups.set(key, [t]); else group.push(t) }
  for (const [i, t] of plan.threads.entries()) {
    const lit = shine.line(t.flow, [t.keeper]), shows = drawnAs(t, lit, shine.whole)
    if (t.breaksAt !== null && shows === 'light') continue
    if (shows === 'light') drawThread(o, t, most / 20, most / BEADS, lit ? 1 : DIM, i, shine.whole)
    else if (shows === 'dots') dotted(o, t.points.filter(([x]) => !shine.whole || t.until === null || x <= t.until), shade(t.tint, 0.66), shine.whole ? 0.5 : 1)
  }
  // Over the others: what did not arrive is worth more than what did.
  for (const t of plan.threads) {
    const { tint, points, breaksAt, until } = t, lit = shine.line(t.flow, [t.keeper])
    if (breaksAt === null || drawnAs(t, lit, shine.whole) !== 'light') continue
    const alpha = lit ? 1 : DIM
    drawBroken(o, points.filter(([, , along]) => along <= breaksAt), tint, alpha)
    dotted(o, points.filter(([x, , along]) => along > breaksAt + 22 && (!shine.whole || until === null || x <= until)), OUT, alpha)
  }
  for (const { flow, tint, points } of stubs) drawBroken(o, points, tint, shine.flow(flow) ? 1 : DIM)
  for (const row of plan.column.rows) { drawGraph(o, row, share); drawSocket(o, row, row.x + row.w + 7, shine.flow(row.flow.id) ? 1 : DIM) }
  for (const chip of plan.column.chips) {
    const { flow } = chip, alone = chip.nameWidth === 0, side = alone ? 3 : 2, left = alone ? chip.x + 7 : chip.x
    o.globalAlpha = shine.flow(flow.id) ? 1 : DIM
    o.fillStyle = flow.lost !== null ? 'rgb(255,74,52)' : !flow.on ? OUT : shade(flow.tint, flow.delivered === 0 ? 0.5 : 0.82)
    const sign = flow.owner === 'other' ? PERSON : flow.canChange ? null : LOCK
    if (sign !== null) { drawSign(o, sign, left, Math.round(chip.y + chip.h / 2), 1.5); continue }
    for (let i = 0; i < side * side; i++) o.fillRect(left + (i % side) * 3, Math.round(chip.y + chip.h / 2 - side * 1.5) + Math.floor(i / side) * 3, 2, 2)
  }
  o.globalAlpha = 1
  for (const threads of groups.values()) { const t = threads[0]; if (t !== undefined) drawWaiting(o, threads, shine.line(t.flow, [t.keeper]) ? 1 : DIM) }
  o.globalAlpha = shine.whole ? 1 : 0.35
  for (const seat of plan.seats) {
    const keeper = seat.kind === 'panel' && shine.keeper(seat.keeper) ? keepers.get(seat.keeper) : undefined
    if (keeper !== undefined) drawTurns(o, seat, keeper, candle(seat.keeper))
  }
  for (const place of plan.free) drawFree(o, place, Math.min(place.h - (place.h > 40 ? 8 : 3), 60))
}
