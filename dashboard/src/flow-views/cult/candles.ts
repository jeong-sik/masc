/** Everybody who stands in the hall, and the red cloth of waiting work below those on the floor. */

import { randomOf } from '../kit/seeds'
import type { Plan, Soul } from './plan'
import type { Look, Sprites } from '../kit/candles/sprites'
import { BLOOD, DARK, DIM, INK, mix } from '../kit/candles/tints'
import { waxFor } from './wax'

type Context = CanvasRenderingContext2D

const TAU = Math.PI * 2, DRIPS_FROM = 6

export interface FrontLight { readonly soul: (name: string) => number; readonly share: (flow: string, keeper: string) => number }

/** Those for whom only a view of the picture changes: how they stand, and not how their flames move. */
export const frontKey = (plan: Plan): string => JSON.stringify(plan.souls.map((s) => [s.name, s.keeper.activity, s.seat.x, s.foot, s.k, s.mood, s.burnt, s.cloth, s.wide]))

export function paintSouls(g: Context, plan: Plan, sprites: Sprites, light: FrontLight): void {
  for (const soul of plan.souls) {
    const on = light.soul(soul.name), draw = (look: Look) => { const { canvas, foot, width, height } = sprites.of(soul.name, soul.k, soul.mood, soul.burnt, look); g.drawImage(canvas, -foot.x, -foot.y, width, height) }
    g.save()
    if (soul.keeper.activity === 'down') { g.translate(soul.seat.x - (soul.foot - soul.top) / 2, soul.foot - soul.half); g.rotate(-Math.PI / 2); g.translate(0, soul.foot - soul.top) } else g.translate(soul.seat.x, soul.foot)
    if (on < 1) draw('shade')
    g.globalAlpha = on
    if (on > 0) draw('plain')
    g.restore()
  }
  for (const soul of plan.souls) if (soul.cloth !== null) paintCloth(g, plan, soul, light)
}

interface Finger { readonly a: number; readonly b: number; readonly end: number }

function fingersOf(soul: Soul, w: number, h: number): readonly Finger[] {
  const count = Math.max(1, Math.round(w / 21)), each = w / count, random = randomOf(soul.name), x0 = soul.seat.x - w / 2
  return Array.from({ length: count }, (_, i) => ({ a: x0 + i * each, b: x0 + (i + 1) * each, end: h * (soul.wide ? 0.86 + 0.17 * random() : 0.8 + 0.24 * random()) }))
}

function clothPath(soul: Soul, fingers: readonly Finger[], lip: number, w: number, grow: number): Path2D {
  const path = new Path2D(), top = lip - 6, foot = Math.min(soul.seat.w / 2 - 3, Math.max(w / 2 + 7, soul.half * 0.96)), first = fingers[0], last = fingers.at(-1)
  path.ellipse(soul.seat.x, lip - 5, foot + grow, 8 + grow, 0, 0, TAU, true)
  if (first === undefined || last === undefined) return path
  path.moveTo(first.a - grow, top)
  for (const [i, f] of fingers.entries()) {
    const isLast = f === last, a = i === 0 ? f.a - grow : f.a + 1.2, b = isLast ? f.b + grow : f.b - 1.2, r = (b - a) / 2, bottom = top + 6 + f.end + grow
    path.lineTo(a, bottom - r)
    path.arc((a + b) / 2, bottom - r, r, Math.PI, 0, true)
    if (!isLast) path.lineTo(b, bottom - r * 1.7)
  }
  path.lineTo(last.b + grow, top)
  path.closePath()
  return path
}

function paintCloth(g: Context, plan: Plan, soul: Soul, light: FrontLight): void {
  const { cloth, keeper } = soul, { lip } = plan.hall.lines, on = light.soul(soul.name)
  if (cloth === null) return
  const { w, h, shares } = cloth, fingers = fingersOf(soul, w, h), x0 = soul.seat.x - w / 2, sink = DIM * (1 - on), each = w / fingers.length
  g.fillStyle = INK
  g.fill(clothPath(soul, fingers, lip, w, 4))
  g.save()
  g.clip(clothPath(soul, fingers, lip, w, 0))
  const wide = soul.seat.w / 2
  g.fillStyle = mix(BLOOD, DARK, sink)
  g.fillRect(soul.seat.x - wide, lip - 30, wide * 2, h + 60)
  g.fillStyle = mix('#a30b28', DARK, sink)
  for (const f of fingers) g.fillRect(f.b - each * 0.26, lip + 4, each * 0.26, h + 40)
  g.fillStyle = mix('#f23a52', DARK, sink)
  g.fillRect(soul.seat.x - wide, lip - 13, wide * 2, 4)
  // What the flows left there, each in its own wax, from the side it runs down on.
  let left = x0, right = x0 + w
  for (const share of shares) {
    const part = Math.max(5, w * Math.min(1, share.count / Math.max(1, keeper.backlog ?? 1))), wax = waxFor(share.tint, true, light.share(share.flow, soul.name)), start = share.side < 0 ? left : right - part
    const outside = share.side < 0 ? left === x0 : right === x0 + w
    g.fillStyle = wax.main
    g.fillRect(start - (outside && share.side < 0 ? wide : 0), lip - 30, part + (outside ? wide : 0), h + 60)
    g.fillStyle = wax.deep
    g.fillRect(start + part - Math.min(8, part * 0.3), lip + 4, Math.min(8, part * 0.3), h + 40)
    g.fillStyle = INK
    g.fillRect(share.side < 0 ? start + part - 1 : start - 2, lip - 30, 3.2, h + 60)
    if (share.side < 0) left += part; else right -= part
  }
  g.restore()
  // Where much waits it drips.
  if ((keeper.backlog ?? 0) >= DRIPS_FROM && !soul.wide) for (const [i, f] of fingers.entries()) if (i % 2 === 1 || fingers.length === 1) {
    const x = (f.a + f.b) / 2, y = lip + f.end + 15
    if (y > plan.hall.lines.face - 54 * plan.hall.lines.s) continue
    for (const [colour, r] of [[INK, 7], [mix(BLOOD, DARK, sink), 3.4]] as const) { g.fillStyle = colour; g.beginPath(); g.moveTo(x, y - r * 2); g.quadraticCurveTo(x + r * 1.4, y, x, y + r); g.quadraticCurveTo(x - r * 1.4, y, x, y - r * 2); g.fill() }
  }
}
