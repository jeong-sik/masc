/** Paints cables: a dark rim, the jacket, light inside it, a line of gloss, and a shadow that falls on the desk. */

import { branchKey } from '../scene'
import type { Lighting } from '../kit/lighting'
import { trackOf, pointAt, type Lead, type Point, type Track, type Trunk } from './cables'
import type { Plan } from './plan'
import { UNLIT, hueOf, type Hue } from './tints'
import { clamp } from './type'

type Context = CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D

const DESK_SHADE = '120 28 58'
const PLASTIC_SHADE = '62 42 14'

function trace(c: Context, path: readonly Point[], dx = 0, dy = 0): void {
  c.beginPath()
  path.forEach(([x, y], i) => { if (i === 0) c.moveTo(x + dx, y + dy); else c.lineTo(x + dx, y + dy) })
}

export function tube(c: Context, path: readonly Point[], w: number, hue: Hue, shown = 1): void {
  c.lineCap = 'round'
  c.lineJoin = 'round'
  const stroke = (color: string, wide: number, shift: number, strength = 1) => {
    trace(c, path, -w * shift * 0.66, -w * shift)
    c.strokeStyle = color
    c.lineWidth = wide
    c.globalAlpha = strength * shown
    c.stroke()
  }
  stroke(hue.deep, w, 0)
  stroke(hue.main, w * 0.8, 0.07)
  if (w > 2.8) stroke(hue.light, w * 0.32, 0.17, 0.6)
  if (w > 4.6) stroke('#fff', w * 0.11, 0.24, 0.7)
  c.globalAlpha = 1
}

/** Far and soft where the cable hangs over the desk. */
export function deskShadow(c: Context, path: readonly Point[], w: number): void {
  c.lineCap = 'round'
  c.lineJoin = 'round'
  c.strokeStyle = `rgb(${DESK_SHADE})`
  trace(c, path, 12, 19)
  if (w < 3.4) { c.globalAlpha = 0.09; c.lineWidth = w + 2.5; c.stroke(); c.globalAlpha = 1; return }
  for (const [more, strength] of [[15, 0.05], [9, 0.08], [4, 0.1], [0, 0.12]] as const) { c.globalAlpha = strength; c.lineWidth = w + more; c.stroke() }
  c.globalAlpha = 1
}

function plasticShadow(c: Context, path: readonly Point[], w: number): void {
  c.lineCap = 'round'
  c.lineJoin = 'round'
  c.strokeStyle = `rgb(${PLASTIC_SHADE})`
  trace(c, path, 1.5, 3.5)
  for (const [more, strength] of [[3, 0.12], [0, 0.26]] as const) { c.globalAlpha = strength; c.lineWidth = w + more; c.stroke() }
  c.globalAlpha = 1
}

const inside = (c: Context, x: number, w: number, h: number, paint: () => void) => { c.save(); c.beginPath(); c.rect(x, 0, w, h); c.clip(); paint(); c.restore() }

export const hueFor = (trunk: Trunk): Hue => trunk.on ? hueOf(trunk.tint) : UNLIT

/** How strong the colour is of a cable that nothing went through. */
const PALE = 0.55

/** A lead that broke: its copper stands out at both ends, and a spark leaps across. */
function torn(c: Context, { drop, w: whole, r, x, y }: Lead, hue: Hue): void {
  const w = Math.max(3.4, whole), [first] = drop
  if (first === undefined) return
  const long = drop.reduce((all, [px, py], i) => { const [qx, qy] = drop[i - 1] ?? first; return all + Math.hypot(px - qx, py - qy) }, 0)
  let gone = 0
  const kept = drop.filter(([px, py], i) => { const [qx, qy] = drop[i - 1] ?? first; gone += Math.hypot(px - qx, py - qy); return gone < long - r - 11 }), end = kept.at(-1) ?? first
  tube(c, kept.length > 1 ? kept : [first, [first[0] + 5, first[1]]], w, hue)
  c.save()
  c.lineCap = 'round'
  for (const [px, py, way] of [[end[0], end[1], 1], [x, y - r, -1]] as const) {
    for (const side of [-1, -0.3, 0.35, 1]) { c.strokeStyle = side < 0 ? '#8A3B0C' : '#FFB45A'; c.lineWidth = 1.2; c.beginPath(); c.moveTo(px + side * w * 0.3, py); c.lineTo(px + side * w * 0.95, py + way * (4.5 - Math.abs(side))); c.stroke() }
  }
  const spikes = 11, star = new Path2D()
  for (let i = 0; i < spikes * 2; i++) { const a = i * Math.PI / spikes - 0.3, far = i % 2 === 0 ? r + 9 + (i % 4) * 1.6 : r + 2.5; if (i === 0) star.moveTo(x + Math.cos(a) * far, y + Math.sin(a) * far); else star.lineTo(x + Math.cos(a) * far, y + Math.sin(a) * far) }
  star.closePath()
  c.fillStyle = '#E5261B'; c.fill(star)
  c.translate(x, y); c.scale(0.72, 0.72); c.translate(-x, -y)
  c.fillStyle = '#FFD23F'; c.fill(star)
  c.restore()
}

export interface Shown { readonly trunk: Trunk; readonly path: readonly Point[] }

/** Paints cables with what is lit in front, and the rest pale behind. `without` is the end in the hand. */
export function paintCables(c: Context, ghost: OffscreenCanvasRenderingContext2D, plan: Plan, shown: readonly Shown[], light: Lighting, scale: number, without: { readonly flow: string; readonly end: string } | null): void {
  const { rack, boardBody, width, height } = plan, right = rack.x + rack.w, left = boardBody.x
  const lifted = (trunk: Trunk, end: string) => without !== null && without.flow === trunk.flow && without.end === end
  const parts = shown.map(({ trunk, path }) => {
    const leads = trunk.leads.filter((l) => !lifted(trunk, l.end) && (!l.quiet || (!light.whole && light.line(trunk.flow, [l.keeper])))), lit = leads.filter((l) => light.whole || light.line(trunk.flow, [l.keeper]))
    return { trunk, path, leads, lit, on: lit.length > 0, last: light.whole ? Infinity : Math.max(...lit.map((l) => l.lane)) }
  }).filter((p) => p.leads.length > 0).sort((a, b) => a.trunk.w - b.trunk.w)

  const lane = (p: typeof parts[number], to: number) => p.trunk.taper.filter((t) => t.to > t.from && t.to <= to + 0.5).map((t): readonly [readonly Point[], number] => [[[t.from, p.trunk.end[1]], [t.to, p.trunk.end[1]]], t.w])
  for (const p of parts.filter((q) => q.on)) {
    inside(c, right, left - right, height, () => { deskShadow(c, p.path, p.trunk.w) })
    inside(c, 0, right, height, () => { plasticShadow(c, p.path, p.trunk.w) })
    inside(c, left, width - left, height, () => {
      for (const [path, w] of lane(p, p.last)) plasticShadow(c, path, w)
      for (const lead of p.lit) if (!lead.torn) plasticShadow(c, lead.drop, lead.w)
    })
  }
  const paint = (into: Context, bright: boolean) => {
    for (const p of parts) {
      const hue = hueFor(p.trunk), shown = p.trunk.idle ? PALE : 1
      if (p.trunk.laying) { into.save(); into.setLineDash([p.trunk.w * 2.2, p.trunk.w * 2.6]) }
      if (p.on === bright) {
        tube(into, p.path, p.trunk.w, hue, shown)
        for (const [path, w] of lane(p, bright ? p.last : Infinity)) tube(into, path, w, hue, shown)
      }
      for (const lead of p.leads) {
        if (p.lit.includes(lead) !== bright) continue
        if (lead.torn) torn(into, lead, hue)
        else tube(into, lead.drop, lead.w, hue, lead.idle ? PALE : 1)
      }
      if (p.trunk.laying) into.restore()
    }
  }
  if (!light.whole) {
    ghost.setTransform(scale, 0, 0, scale, 0, 0)
    ghost.clearRect(0, 0, width, height)
    paint(ghost, false)
    c.save()
    c.globalAlpha = 0.16
    c.drawImage(ghost.canvas, 0, 0, width, height)
    c.restore()
  }
  paint(c, true)
}

export interface Spark { readonly flow: string; readonly end: string; readonly at: number }
/** Seconds a delivery is on its way, and seconds its ring takes to fade. */
export const TRAVEL = 1.25
export const LANDING = 0.45

const tracks = new WeakMap<Plan, Map<string, Track>>()
function trackFor(plan: Plan, trunk: Trunk, k: number, path: readonly Point[]): Track | null {
  const lead = trunk.leads[k]
  if (lead === undefined) return null
  const known = tracks.get(plan) ?? new Map<string, Track>()
  tracks.set(plan, known)
  const key = branchKey(trunk.flow, lead.end, lead.keeper), track = known.get(key) ?? trackOf(lead, path)
  known.set(key, track)
  return track
}

/** Light that runs through a cable: one for each delivery, once. */
export function paintSparks(c: Context, plan: Plan, sparks: readonly Spark[], now: number): void {
  for (const spark of sparks) {
    const gone = (now - spark.at) / TRAVEL
    if (gone < 0) continue
    plan.cables.trunks.forEach((trunk, i) => {
      if (trunk.flow !== spark.flow || trunk.laying || trunk.quiet) return
      trunk.leads.forEach((lead, k) => {
        if (lead.end !== spark.end) return
        const track = trackFor(plan, trunk, k, plan.paths[i] ?? []), hue = hueFor(trunk)
        if (track === null) return
        if (gone >= 1) {
          const u = clamp(0, (now - spark.at - TRAVEL) / LANDING, 1)
          c.globalAlpha = 1 - u
          c.strokeStyle = hue.main
          c.lineWidth = 3.5 * (1 - u) + 0.5
          c.beginPath(); c.arc(lead.x, lead.y, lead.r + 14 * u, 0, 7); c.stroke()
          c.globalAlpha = 1
          return
        }
        const d = (1 - (1 - gone) ** 1.35) * track.long, w = d < track.long * 0.75 ? Math.max(4, trunk.w) : Math.max(4, lead.w), long = 34 + w * 1.6
        const piece = (from: number, to: number): Point[] => Array.from({ length: 9 }, (_, n) => pointAt(track, clamp(0, from + (to - from) * n / 8, track.long)))
        c.lineCap = 'round'
        c.lineJoin = 'round'
        for (const [share, wide, color, strength] of [[1, 0.9, hue.light, 0.55], [0.66, 0.66, hue.light, 0.9], [0.34, 0.4, '#fff', 1]] as const) {
          trace(c, piece(d - long * share / 2, d + long * share / 2))
          c.globalAlpha = strength
          c.strokeStyle = color
          c.lineWidth = w * wide
          c.stroke()
        }
        c.globalAlpha = 1
      })
    })
  }
}
