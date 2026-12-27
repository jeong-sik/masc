/** What lies over everybody: the wax in the hand, lines not yet laid, the ends it could take, and a blink now and then. */

import { flowOf, type Pull } from '../kit/hand'
import type { Lighting } from '../kit/lighting'
import { hashOf } from '../kit/seeds'
import type { Thing } from '../look'
import type { FlowScene } from '../scene'
import { isLocked } from './marks'
import type { Moon } from './moons'
import type { Plan, Soul } from './plan'
import { curve, pointOn, sampled, type Run } from './runs'
import type { Sprites } from '../kit/candles/sprites'
import type { Strand } from './strand'
import { INK, waxOf } from '../kit/candles/tints'

type Context = CanvasRenderingContext2D

const TAU = Math.PI * 2, BLINK_EVERY_SEC = 5.6, BLINK_SEC = 0.15

export interface Touch {
  readonly laying: FlowScene['laying']
  readonly lit: Thing | null
  readonly pull: Pull | null
  readonly shine: Lighting
  readonly shows: (run: Run) => boolean
  readonly sprites: Sprites
  readonly strand: Strand
  /** Null when nothing may move. */
  readonly seconds: number | null
  readonly light: (keeper: string) => number
}

/** Answers whether anything is on the canvas now, so that an empty one is not cleared again and again. */
export function paintHand(g: Context, plan: Plan, { laying, lit, pull, shine, shows, sprites, strand, seconds, light }: Touch, wasDrawn: boolean, tint: number): boolean {
  if (wasDrawn) g.clearRect(0, 0, plan.width, plan.height)
  let drawn = false
  if (seconds !== null) for (const soul of plan.souls) {
    if (soul.mood !== 'awake' || soul.seat.place !== 'floor' || light(soul.name) < 1 || (seconds + hashOf(soul.name) % 560 / 100) % BLINK_EVERY_SEC > BLINK_SEC) continue
    const { canvas, foot, width, height } = sprites.of(soul.name, soul.k, 'awake', soul.burnt, 'blink')
    // The cloth lies over its foot, so only its upper part is shown.
    const part = (foot.y - (soul.foot - soul.top) * 0.3) / height
    g.drawImage(canvas, 0, 0, canvas.width, canvas.height * part, soul.seat.x - foot.x, soul.foot - foot.y, width, height * part)
    drawn = true
  }
  for (const { flow, keeper } of laying) drawn = paintLaying(g, plan, flow, keeper) || drawn
  const locked = (flow: string) => plan.moons.some((m) => m.flow.id === flow && isLocked(m.flow))
  const held = plan.moons.find((m) => m.flow.id === (pull === null ? lit?.kind === 'flow' ? lit.id : null : flowOf(pull.grip)))
  if (held !== undefined && !isLocked(held.flow)) paintHalo(g, held)
  if (pull === null) {
    if (lit?.kind !== 'flow') return drawn
    drawn = held !== undefined || drawn
    for (const run of plan.runs) {
      const end = run.points.at(-1)
      if (end === undefined || !shows(run) || locked(run.flow) || !shine.line(run.flow, [run.keeper])) continue
      const r = 6.5 + Math.min(5, run.w * 0.08), y = end.y - (run.far ? 0 : 5)
      for (const [colour, more] of [[INK, 3.6], [waxOf(run.tint).light, 0]] as const) { g.fillStyle = colour; g.beginPath(); g.arc(end.x, y, r + more, 0, TAU); g.fill() }
      drawn = true
    }
    return drawn
  }
  const near = shine.near === null ? undefined : plan.souls.find((s) => s.name === shine.near)
  if (near !== undefined) paintCap(g, near, tint)
  strand.paint(g, plan, pull, tint)
  return true
}

/** The moon under the hand glows at its rim. */
function paintHalo(g: Context, { x, y, r, flow }: Moon): void {
  const wide = Math.max(2.5, Math.min(6, r * 0.05))
  g.strokeStyle = waxOf(flow.tint).light
  g.lineWidth = wide
  g.beginPath(); g.arc(x, y, r + 2 + wide / 2, 0, TAU); g.stroke()
}

/** The candle that would take the wax wears it already. */
function paintCap(g: Context, { seat, top, half, foot }: Soul, tint: number): void {
  const wax = waxOf(tint), b = half + 3, tall = foot - top
  const shape = (grow: number) => {
    const path = new Path2D(), left = seat.x - b - grow, right = seat.x + b + grow, runs = [0.5, 0.26, 0.66, 0.34], w = (right - left) / runs.length
    path.moveTo(left, top + 6)
    path.bezierCurveTo(left, top - tall * 0.16 - grow, right, top - tall * 0.16 - grow, right, top + 6)
    for (const [i, part] of [...runs].reverse().entries()) {
      const to = right - (i + 1) * w, end = top + tall * part * 0.8 + grow
      path.lineTo(to + w, end - w / 2)
      path.arc(to + w / 2, end - w / 2, w / 2, 0, Math.PI)
      if (i < runs.length - 1) path.lineTo(to, top + tall * 0.12 + grow)
    }
    path.closePath()
    return path
  }
  g.fillStyle = INK
  g.fill(shape(4))
  g.fillStyle = wax.main
  g.fill(shape(0))
  g.strokeStyle = wax.light
  g.lineCap = 'round'
  g.lineWidth = Math.max(3, half * 0.13)
  g.beginPath(); g.moveTo(seat.x - half * 0.72, top + tall * 0.02); g.lineTo(seat.x - half * 0.72, top + tall * 0.2); g.stroke()
}

/** A line the server has not answered yet: drops on their way, not yet wax. */
function paintLaying(g: Context, plan: Plan, flow: string, keeper: string): boolean {
  const moon = plan.moons.find((m) => m.flow.id === flow), soul = plan.souls.find((s) => s.name === keeper)
  if (moon === undefined || soul === undefined) return false
  const a = [moon.x, moon.y + moon.r] as const, b = [soul.seat.x, soul.top - 4] as const, points = sampled(curve(a, [a[0], a[1] + (b[1] - a[1]) * 0.5], [b[0], b[1] - (b[1] - a[1]) * 0.5], b)), wax = waxOf(moon.flow.tint), long = points.at(-1)?.l ?? 0, count = Math.max(2, Math.round(long / 27))
  for (const [colour, r, up] of [[INK, 11, 0], [wax.main, 7.4, 0], [wax.light, 2.8, 2.4]] as const) {
    g.fillStyle = colour
    for (let i = 1; i <= count; i++) { const { x, y } = pointOn({ points }, long * i / count); g.beginPath(); g.arc(x - up, y - up, r, 0, TAU); g.fill() }
  }
  return true
}
