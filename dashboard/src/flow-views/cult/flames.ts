/** Fire, and wax on its way: the only things here that move by themselves. */

import type { Plan, Soul } from './plan'
import { halfAt, pointOn, type Run } from './runs'
import type { Sprites } from '../kit/candles/sprites'
import { INK, mix, sunk } from '../kit/candles/tints'
import { waxFor } from './wax'

type Context = CanvasRenderingContext2D

const TAU = Math.PI * 2, SPARKS_FROM = 0.57

function flamePath(g: Context, h: number, w: number, bend: number, twin: boolean): void {
  const lean = bend * w * 0.5
  g.beginPath()
  g.moveTo(0, h * 0.02)
  if (twin) {
    const a = w * 0.62
    g.bezierCurveTo(-a * 1.5, h * 0.04, -a * 1.55, -h * 0.36, -a * 0.95, -h * 0.58)
    g.quadraticCurveTo(-a * 0.62, -h * 0.74, -a * 0.6 + lean, -h * 0.98)
    g.quadraticCurveTo(-a * 0.12, -h * 0.72, 0, -h * 0.5)
    g.quadraticCurveTo(a * 0.2, -h * 0.72, a * 0.72 + lean, -h)
    g.quadraticCurveTo(a * 0.72, -h * 0.74, a, -h * 0.56)
    g.bezierCurveTo(a * 1.55, -h * 0.34, a * 1.5, h * 0.04, 0, h * 0.02)
    return
  }
  g.bezierCurveTo(-w * 0.78, h * 0.02, -w * 0.72, -h * 0.3, -w * 0.4, -h * 0.5)
  g.bezierCurveTo(-w * 0.16, -h * 0.66, -w * 0.04 + lean * 0.4, -h * 0.8, lean, -h)
  g.bezierCurveTo(w * 0.12 + lean * 0.6, -h * 0.78, w * 0.3, -h * 0.64, w * 0.44, -h * 0.46)
  g.bezierCurveTo(w * 0.74, -h * 0.26, w * 0.72, h * 0.02, 0, h * 0.02)
}

export function paintFlame(g: Context, soul: Soul, sprites: Sprites, seconds: number, light: number): void {
  if (soul.flame === null) return
  const { h, w: thin, full } = soul.flame, { outer, heart, lean, twin } = sprites.flameOf(soul.name), own = soul.seat.x * 0.37
  const sway = Math.sin(seconds * 2.6 + own) * 0.5 + Math.sin(seconds * 4.3 + own * 2) * 0.3, tall = h * (1 + 0.03 * Math.sin(seconds * 5.2 + own)), w = thin * (twin ? 1.2 : 1)
  const colour = sunk(outer, light), inside = sunk(heart, light)
  g.save()
  g.translate(soul.seat.x, soul.top + 3)
  g.lineJoin = 'round'
  flamePath(g, tall, w, lean * 6 + sway * 0.5, twin)
  g.strokeStyle = INK
  g.lineWidth = Math.max(5, Math.min(7.6, soul.k * 0.07))
  g.stroke()
  g.fillStyle = colour
  g.fill()
  g.save()
  g.clip()
  g.fillStyle = mix(colour, '#8a0034', 0.26 * light)
  g.beginPath()
  g.ellipse(w * 0.6, -tall * 0.3, w * 0.4, tall * 0.5, 0.12, 0, TAU)
  g.fill()
  g.restore()
  g.translate(0, -1)
  // Wide enough to hold the minutes of a long turn.
  flamePath(g, tall * (0.56 + 0.22 * full), w * (0.56 + 0.4 * full - 0.12 * full * full), lean * 5 + sway * 0.8, twin)
  g.fillStyle = inside
  g.fill()
  // A turn of half an hour and more throws sparks.
  if (full > SPARKS_FROM) for (let i = 0; i < 6; i++) {
    const rise = (seconds * 0.3 + i * 0.37 + own) % 1, side = i % 2 === 0 ? -1 : 1, x = side * w * (0.5 + 0.12 * Math.sin(i * 5 + own)) * (1 - rise * 0.35), y = -tall * (0.42 + rise * 0.62), r = 4.2 * (1 - rise)
    g.fillStyle = i % 3 === 0 ? inside : colour
    g.beginPath(); g.moveTo(x, y - r * 1.6); g.lineTo(x + r, y); g.lineTo(x, y + r * 1.6); g.lineTo(x - r, y); g.fill()
  }
  g.restore()
}

export interface Delivery { readonly flow: string; readonly end: string; readonly at: number }

const TRAVEL_SEC = 1.15, SPLASH_SEC = 0.6
export const DELIVERY_LASTS = TRAVEL_SEC + SPLASH_SEC

/** A lump of wax goes down once, and the pool at its end rises. The moon it left swells for a moment. */
export function paintDelivery(g: Context, plan: Plan, { flow, end, at }: Delivery, seconds: number): void {
  const t = seconds - at, moon = plan.moons.find((m) => m.flow.id === flow)
  if (t < 0 || t > DELIVERY_LASTS || moon === undefined) return
  const wax = waxFor(moon.flow.tint, moon.flow.on, 1)
  if (t < 0.5) { g.strokeStyle = wax.light; g.globalAlpha = 1 - t / 0.5; g.lineWidth = 5; g.beginPath(); g.arc(moon.x, moon.y, moon.r + 7 + t * 26, 0, TAU); g.stroke(); g.globalAlpha = 1 }
  for (const run of plan.runs) {
    if (run.flow !== flow || run.end !== end || run.far) continue
    const gone = Math.min(1, t / TRAVEL_SEC), middle = run.long * gone * gone * (3 - 2 * gone)
    if (t < TRAVEL_SEC) {
      lump(g, run, middle, 4, INK)
      lump(g, run, middle, 0, wax.main)
      const p = pointOn(run, middle), r = 2.5 + run.w * 0.12
      g.fillStyle = '#ffffff'
      g.beginPath(); g.ellipse(p.x + p.nx * run.w * 0.3, p.y + p.ny * run.w * 0.3, r, r * 1.7, Math.atan2(p.nx, -p.ny), 0, TAU); g.fill()
      continue
    }
    const after = (t - TRAVEL_SEC) / SPLASH_SEC, foot = run.points.at(-1)
    if (foot === undefined) continue
    g.globalAlpha = 1 - after
    g.strokeStyle = wax.light
    g.lineWidth = 4
    g.beginPath(); g.ellipse(foot.x, foot.y, (run.w * 0.6 + 10) * (1 + after * 0.9), 9 * (1 + after * 0.9), 0, 0, TAU); g.stroke()
    g.globalAlpha = 1
  }
}

function lump(g: Context, run: Run, middle: number, grow: number, colour: string): void {
  const reach = 15 + run.w * 0.5, points = Array.from({ length: 13 }, (_, i) => pointOn(run, Math.min(run.long, Math.max(0, middle + (i / 6 - 1) * reach))))
  const half = (l: number) => { const u = Math.max(0, 1 - ((l - middle) / reach) ** 2); return halfAt(run, l) * (u > 0 ? 1 : 0.9) + u * (3.5 + run.w * 0.2) + grow }
  g.fillStyle = colour
  g.beginPath()
  for (const p of points) { const h = half(p.l); g.lineTo(p.x + p.nx * h, p.y + p.ny * h) }
  for (const p of [...points].reverse()) { const h = half(p.l); g.lineTo(p.x - p.nx * h, p.y - p.ny * h) }
  g.closePath()
  g.fill()
}
