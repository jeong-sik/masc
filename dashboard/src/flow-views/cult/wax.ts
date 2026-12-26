/** Moons that melt and the wax that runs out of them: ink first, then colour, then gloss. */

import { FLOW_TINTS } from '../scene'
import { randomOf } from '../kit/seeds'
import { HORNED, NEW_MOON } from './arches'
import { coreOf, type Moon } from './moons'
import { isLocked, paintChains, paintCrack } from './marks'
import { halfAt, piecesOf, pointOn, type Run, type Sample } from './runs'
import { ASH, DARK, DIM, INK, mix, sinkWax, sunk, waxOf, type Wax } from '../kit/candles/tints'

type Context = CanvasRenderingContext2D

const TAU = Math.PI * 2, OUTLINE = 3.8

/** The colours of a flow, by how brightly it is lit. One that is off has gone cold. */
export function waxFor(tint: number, on: boolean, light: number): Wax {
  const wax = waxOf(tint % FLOW_TINTS)
  return sinkWax(on ? wax : sinkWax(wax, ASH, 0.74), DARK, DIM * (1 - light))
}

const disc = (g: Context, x: number, y: number, r: number, colour: string) => { g.fillStyle = colour; g.beginPath(); g.arc(x, y, r, 0, TAU); g.fill() }

/** Some of a run between two of its sides: -1 to 1 is all of its width. */
function strip(g: Context, run: Run, points: readonly Sample[], a: number, b: number, grow: number): void {
  g.beginPath()
  for (const p of points) { const h = (halfAt(run, p.l) + grow) * a; g.lineTo(p.x + p.nx * h, p.y + p.ny * h) }
  for (const p of [...points].reverse()) { const h = (halfAt(run, p.l) + grow) * b; g.lineTo(p.x + p.nx * h, p.y + p.ny * h) }
  g.closePath()
  g.fill()
}

const BEADS = 15

/** A line through which nothing came today: drops that hang on a thread. */
function beads(g: Context, run: Run, r: number): void {
  for (let l = 10; l < run.long - 4; l += BEADS) {
    if (run.torn !== null && Math.abs(l - run.torn.l) < 20) continue
    const p = pointOn(run, l)
    g.beginPath(); g.arc(p.x, p.y, r, 0, TAU); g.fill()
  }
}

function along(g: Context, run: Run, points: readonly Sample[], side: number): void {
  g.beginPath()
  for (const p of points) { const h = halfAt(run, p.l) * side; g.lineTo(p.x + p.nx * h, p.y + p.ny * h) }
  g.stroke()
}

/** The pool it makes where it arrives. */
function pool(g: Context, run: Run, grow: number): void {
  const end = run.points.at(-1)
  if (end === undefined) return
  g.beginPath()
  g.ellipse(end.x, end.y, run.w * 0.6 + 8 + grow, Math.min(9, 4.5 + run.w * 0.07) + grow, 0, 0, TAU)
  g.fill()
}

export function paintRun(g: Context, run: Run, light: number): void {
  const wax = waxFor(run.tint, run.on, light)
  if (run.dry) { g.fillStyle = wax.main; beads(g, run, 2.8); return }
  g.fillStyle = wax.deep
  if (!run.far) pool(g, run, 0)
  const from = run.points[0], to = run.points.at(-1)
  if (from === undefined || to === undefined) return
  // It thickens and darkens as it cools.
  const cooling = g.createLinearGradient(from.x, from.y, to.x, to.y)
  cooling.addColorStop(0, wax.main)
  cooling.addColorStop(0.4, wax.main)
  cooling.addColorStop(1, mix(wax.main, wax.deep, 0.7))
  const pieces = piecesOf(run)
  g.fillStyle = cooling
  for (const piece of pieces) strip(g, run, piece, 1, -1, 0)
  if (run.w > 9) { g.fillStyle = wax.deep; for (const piece of pieces) strip(g, run, piece, -0.5, -1, 0) }
  g.strokeStyle = wax.light
  g.lineWidth = run.w > 9 ? Math.min(7, 2.4 + run.w * 0.07) : 2.4
  g.setLineDash([26 + run.w * 0.5, 16 + run.w * 0.24, 0.1, 14 + run.w * 0.22, 0.1, 20 + run.w * 0.3])
  g.lineDashOffset = -run.seed * 90
  for (const piece of pieces) along(g, run, piece, run.w > 9 ? 0.56 : 0.1)
  if (run.w > 30) { g.lineWidth *= 0.8; g.setLineDash([18, 70, 0.1, 40]); for (const piece of pieces) along(g, run, piece, 0.12) }
  g.setLineDash([])
}

export function inkRun(g: Context, run: Run): void {
  g.fillStyle = INK
  if (run.dry) { beads(g, run, 5.2); return }
  for (const piece of piecesOf(run)) strip(g, run, piece, 1, -1, OUTLINE)
  if (!run.far) pool(g, run, 3.4)
}

/** Light that slides down wax which came a short while ago. */
export function gleam(g: Context, run: Run, seconds: number): void {
  const from = (seconds * 26 + run.seed * run.long) % (run.long + 60) - 30, wax = waxFor(run.tint, run.on, 1)
  g.strokeStyle = mix(wax.light, '#ffffff', 0.6)
  g.lineWidth = Math.max(2.4, Math.min(6, run.w * 0.12))
  g.beginPath()
  for (let i = 0; i <= 5; i++) {
    const l = from + i * (5 + run.w * 0.12)
    if (l < 8 || l > run.long - 12) continue
    const p = pointOn(run, l), h = halfAt(run, l) * (run.w > 9 ? 0.56 : 0.1)
    g.lineTo(p.x + p.nx * h, p.y + p.ny * h)
  }
  g.stroke()
}

export interface Disc { readonly x: number; readonly y: number; readonly r: number }

export function horn({ x, y, r }: Disc, m: number, grow: number): Path2D {
  const path = new Path2D(), p = (dx: number, dy: number, gx = 0, gy = 0) => [x + m * (r * dx + gx), y + r * dy + gy] as const
  path.moveTo(...p(0.36, -0.86, -grow, -grow * 0.4))
  path.bezierCurveTo(...p(0.72, -0.98, 0, -grow), ...p(1, -0.84, 0, -grow), ...p(1.2, -1.02, grow * 0.8, -grow * 1.6))
  path.bezierCurveTo(...p(1.24, -0.6, grow), ...p(1.02, -0.44, grow, grow), ...p(0.78, -0.56, grow * 0.4, grow))
  path.closePath()
  return path
}

function drips(moon: Moon): readonly { readonly x: number; readonly y: number; readonly w: number; readonly l: number }[] {
  if (moon.r < 18) return []
  const random = randomOf(moon.flow.id), places = moon.r < HORNED ? [-0.56, -0.2, 0.16, 0.52] : [-0.82, -0.55, -0.24, 0.1, 0.4, 0.7, 0.86]
  return places.map((u) => ({ x: moon.x + u * moon.r, y: moon.y + Math.sqrt(1 - u * u) * moon.r * 0.8, w: Math.max(5, moon.r * (0.07 + 0.05 * random())), l: moon.r * (0.26 + 0.34 * random()) }))
}

function drop(g: Context, { x, y, w, l }: ReturnType<typeof drips>[number], grow: number): void {
  const half = w / 2 + grow
  g.beginPath()
  g.moveTo(x - half * 1.5, y)
  g.quadraticCurveTo(x - half * 0.8, y + l * 0.5, x - half, y + l)
  g.arc(x, y + l, half, Math.PI, 0, true)
  g.quadraticCurveTo(x + half * 0.8, y + l * 0.5, x + half * 1.5, y)
  g.closePath()
  g.fill()
}

export function inkMoon(g: Context, moon: Moon): void {
  g.fillStyle = INK
  const bleeds = moon.as === 'vault' && !isDark(moon)
  if (isHorned(moon)) for (const m of [-1, 1]) g.fill(horn(moon, m, moon.r > 100 ? 5 : 4))
  if (bleeds) for (const d of drips(moon)) drop(g, d, OUTLINE)
  disc(g, moon.x, moon.y, moon.r + (moon.r > 40 ? 5 : OUTLINE), INK)
}

/** Whether there is room for a word in it. */
export const saysOff = (moon: Moon): boolean => moon.r >= 14

/** Nothing came through it today: a new moon. */
export const isDark = (moon: Moon): boolean => moon.flow.delivered === 0

const isHorned = (moon: Moon): boolean => moon.r >= HORNED || (moon.as === 'vault' && moon.r >= NEW_MOON && isDark(moon))

export function horns(g: Context | OffscreenCanvasRenderingContext2D, disc: Disc, light: number): void {
  const { x, y, r } = disc, bone = sunk('#f6e0b8', light), shade = sunk('#d79a72', light)
  for (const m of [-1, 1]) {
    const shape = horn(disc, m, 0)
    g.fillStyle = bone
    g.fill(shape)
    g.save()
    g.clip(shape)
    g.fillStyle = shade
    g.beginPath()
    g.moveTo(x + m * r * 1.2, y - r * 1.02)
    g.quadraticCurveTo(x + m * r * 1.06, y - r * 0.72, x + m * r * 0.68, y - r * 0.64)
    g.lineTo(x + m * r * 0.78, y - r * 0.26); g.lineTo(x + m * r * 1.6, y - r * 0.36)
    g.fill()
    g.restore()
  }
}

export function paintMoon(g: Context, moon: Moon, light: number): void {
  paintDisc(g, moon, light)
  if (moon.flow.lost !== null && moon.r > 13) paintCrack(g, moon)
  if (isLocked(moon.flow)) paintChains(g, moon, light)
}

function paintDisc(g: Context, moon: Moon, light: number): void {
  const { x, y, r, flow } = moon, wax = waxFor(flow.tint, flow.on, light)
  if (isHorned(moon)) horns(g, moon, isDark(moon) ? light * 0.5 : light)
  if (isDark(moon) && flow.on) {
    disc(g, x, y, r, mix(wax.main, '#2a0b33', 0.36))
    disc(g, x + r * 0.28, y - r * 0.2, r * 0.86, mix(wax.deep, '#1b0516', 0.86))
    return
  }
  g.fillStyle = wax.main
  if (moon.as === 'vault') for (const d of drips(moon)) drop(g, d, 0)
  if (r < HORNED) {
    disc(g, x, y, r, wax.main)
    g.save()
    g.beginPath(); g.arc(x, y, r, 0, TAU); g.clip()
    disc(g, x - r * 0.16, y - r * 0.18, r * 0.86, wax.light)
    g.restore()
    // Switched off, it sleeps. A larger one says so in words.
    if (!flow.on && !saysOff(moon)) { g.strokeStyle = INK; g.lineCap = 'round'; g.lineWidth = Math.max(1.8, r * 0.17); g.beginPath(); g.arc(x, y - r * 0.16, r * 0.44, 0.5, Math.PI - 0.5); g.stroke() }
    return
  }
  disc(g, x, y, r, wax.main)
  disc(g, x, y, r * 0.96, wax.deep)
  ring(g, moon, wax.light)
  const core = coreOf(r), rim = r * (r > 100 ? 0.026 : 0.035)
  disc(g, x, y, core, INK)
  disc(g, x, y, core - rim, wax.main)
  g.save()
  g.beginPath(); g.arc(x, y, core - rim, 0, TAU); g.clip()
  disc(g, x - core * 0.07, y - core * 0.09, core * 0.95, wax.light)
  g.restore()
}

/** The half hours of the last day around the disc, the running one just left of the top. */
function ring(g: Context, { x, y, r, flow }: Moon, colour: string): void {
  const { day } = flow
  if (day === null) return
  const most = Math.max(1, ...day.map((n) => n ?? 0)), step = TAU / day.length, core = coreOf(r) / r
  g.strokeStyle = colour
  g.lineCap = 'round'
  g.lineWidth = Math.max(1.6, r * step * 0.56 * core)
  g.beginPath()
  for (const [i, n] of day.entries()) {
    if (n === null || n === 0) continue
    const a = -Math.PI / 2 + (i + 0.5) * step, from = r * (core + 0.045), to = r * (core + 0.055 + (0.89 - core) * n / most)
    g.moveTo(x + from * Math.cos(a), y + from * Math.sin(a))
    g.lineTo(x + to * Math.cos(a), y + to * Math.sin(a))
  }
  g.stroke()
}
