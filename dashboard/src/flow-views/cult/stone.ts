/** The hall itself: arches, ledges, niches. It is drawn once and stands until somebody comes, goes, or burns longer. */

import type { Flame } from '../candle'
import { sheet, type Sheet } from '../kit/sheets'
import type { Moon } from './moons'
import type { Plan, Soul } from './plan'
import { INK, mix, NIGHT, waxOf } from '../kit/candles/tints'
import { horn, horns, type Disc } from './wax'

type Context = OffscreenCanvasRenderingContext2D

export interface Stone { readonly sheet: Sheet; /** What stays alight while a flow is lit. */ readonly arches: readonly { readonly flows: readonly string[]; readonly path: Path2D }[] }

const GLASS: Record<Flame, string> = { ember: '#b3203a', azure: '#2b3fb0', jade: '#0f7a5c', violet: '#6a2bbd', pink: '#b01c78', gold: '#a8421e' }
const HEATS = 6

function arch(x0: number, x1: number, base: number, spring: number, apex: number): Path2D {
  const m = (x0 + x1) / 2, lean = (m - x0) * 0.08, up = apex + (spring - apex) * 0.36
  return new Path2D(`M${x0} ${base}V${spring}Q${x0 + lean} ${up} ${m} ${apex}Q${x1 - lean} ${up} ${x1} ${spring}V${base}Z`)
}

/** What the stone shows, so that it is cut anew only when that changes. */
export function stoneKey(plan: Plan, flameOf: (keeper: string) => Flame): string {
  const heaviest = heavy(plan)
  return JSON.stringify([plan.hall.key, plan.hall.sortedAt, plan.hall.lines.band, plan.hall.lines.lip, plan.moons.map((m) => m.flow.tint), heaviest === null ? null : [Math.round(heaviest.x), Math.round(heaviest.y), Math.round(heaviest.r)],
    plan.souls.map((s) => s.seat.place === 'floor' ? [Math.round(s.seat.x), Math.round(s.seat.w), s.flame === null ? 0 : [flameOf(s.name), Math.ceil(s.flame.full * HEATS)]] : 0)])
}

/** What hangs in the hall when there is no flow. */
export const eclipseOf = ({ width, height }: Pick<Plan, 'width' | 'height'>): Disc => ({ x: width / 2, y: height * 0.25, r: Math.min(185, height * 0.2) })

export const heavy = (plan: Plan): Moon | null => plan.moons.find((m) => m.flow.id === plan.hall.vault.main) ?? null

export function cutStone(plan: Plan, scale: number, flameOf: (keeper: string) => Flame): Stone {
  const { width, height, hall } = plan, { lines, vault } = hall, made = sheet(width, height, scale), g = made.context, sun = heavy(plan)
  const fill = (path: Path2D, colour: string) => { g.fillStyle = colour; g.fill(path) }
  const slab = (x: number, y: number, w: number, h: number, colour: string) => { g.fillStyle = colour; g.fillRect(x, y, w, h) }
  slab(0, 0, width, height, NIGHT)

  // Where nobody sleeps upstairs the great arch opens wide behind those on the floor.
  const open = lines.gallery === null ? width * 0.42 : 0
  const arches = [...vault.arches].sort((a) => a.flows.includes(sun?.flow.id ?? '') ? -1 : 1).map((own) => {
    const a = sun === null || !own.flows.includes(sun.flow.id) ? own : { ...own, x0: Math.min(own.x0, sun.x - open), x1: Math.max(own.x1, sun.x + open) }
    const base = a.seated && lines.gallery !== null ? lines.gallery + 6 : lines.lip, isMain = sun !== null && a.flows.includes(sun.flow.id)
    const apex = isMain ? -Math.min(110, (a.x1 - a.x0) * 0.16) : a.x1 > width - 180 ? 168 * lines.s : lines.band > 6 ? lines.band - 26 : 10, spring = apex + (base - apex) * (isMain ? 0.5 : 0.36)
    const outer = arch(a.x0, a.x1, base, spring, apex), wax = waxOf(plan.moons.find((m) => m.flow.id === a.flows[0])?.flow.tint ?? 0), rim = Math.min(18, (a.x1 - a.x0) * 0.06)
    const inner = arch(a.x0 + rim, a.x1 - rim, base, spring + rim * 0.4, apex + rim * 1.6)
    if (isMain) crimson(g, outer, inner, sun.x, sun.y, sun.r)
    // In a hall without a gallery all moons hang under the great arch.
    else if (lines.gallery !== null) { fill(outer, mix('#23082a', wax.glass, 0.5)); fill(inner, wax.glass) }
    return { flows: a.flows, path: outer }
  })
  if (sun === null) {
    const w = width * 0.84, { x, y, r } = eclipseOf(plan)
    crimson(g, arch(x - w / 2, x + w / 2, lines.lip, height * 0.34, -60), arch(x - w / 2 + 22, x + w / 2 - 22, lines.lip, height * 0.35, -28), x, y, r)
    // No flows, no light: something stands before the sun.
    g.fillStyle = INK
    for (const m of [-1, 1]) g.fill(horn({ x, y, r }, m, 5))
    g.beginPath(); g.arc(x, y, r + 5, 0, Math.PI * 2); g.fill()
    horns(g, { x, y, r }, 1)
    g.fillStyle = '#4a0f3c'
    g.beginPath(); g.arc(x, y, r, 0, Math.PI * 2); g.fill()
    g.fillStyle = '#270a27'
    g.beginPath(); g.arc(x, y, r * 0.93, 0, Math.PI * 2); g.fill()
  }
  if (lines.gallery !== null) {
    const { gallery } = lines, seated = vault.arches.filter((a) => a.seated)
    for (const [i, a] of vault.arches.entries()) {
      if (!a.seated) continue
      const x0 = i === 0 ? 0 : a.x0 - 5, x1 = i === vault.arches.length - 1 ? width : a.x1 + 5
      slab(x0, gallery + 4, x1 - x0, lines.lip - gallery, NIGHT)
      slab(x0, gallery, x1 - x0, 11, '#8a1c4c')
    }
    if (seated.length === 0) slab(0, gallery, width, 11, '#8a1c4c')
  }
  niches(plan, fill, flameOf)
  const { lip, crypt } = lines
  slab(0, lip - 27, width, 27, '#4a1034')
  slab(0, lip - 2, width, 12, '#8a1c4c')
  slab(0, lip + 10, width, crypt - lip, '#13030e')
  for (const { x, w } of floorSeats(plan)) fill(arch(x - w / 2 + 3, x + w / 2 - 3, crypt, lip + 82 * lines.s, lip + 22 * lines.s), '#270a27')
  if (hall.crypt !== null) {
    slab(0, crypt, width, height - crypt, '#0b0208')
    slab(0, crypt - 4, width, 7, '#451030')
    for (const seat of hall.crypt.seats) { const k = hall.crypt.k; fill(arch(seat.x - seat.w / 2 + 1.5, seat.x + seat.w / 2 - 1.5, seat.y, seat.y - k * 0.5, seat.y - k * 1.02), '#210719') }
  }
  return { sheet: made, arches }
}

/** The arch of the heaviest moon: crimson, with rays. */
function crimson(g: Context, outer: Path2D, inner: Path2D, x: number, y: number, r: number): void {
  g.fillStyle = '#550a2c'
  g.fill(outer)
  g.save()
  g.fillStyle = '#7a0f36'
  g.fill(inner)
  g.clip(inner)
  g.fillStyle = '#901540'
  g.beginPath()
  for (let i = 0; i < 22; i++) {
    const a = (i + 0.25) / 22 * Math.PI * 2, b = a + Math.PI / 22
    g.moveTo(x, y)
    g.lineTo(x + 1400 * Math.cos(a), y + 1400 * Math.sin(a))
    g.lineTo(x + 1400 * Math.cos(b), y + 1400 * Math.sin(b))
  }
  g.fill()
  g.fillStyle = '#c01f48'
  g.beginPath()
  g.arc(x, y, r * 1.42, 0, Math.PI * 2)
  g.fill()
  g.restore()
}

const floorSeats = (plan: Plan) => [...plan.souls.map((s) => s.seat), ...plan.free].filter((seat) => seat.place === 'floor')

/** Behind each who stands on the floor: glass in the colour of its flame, hotter the longer the turn. */
function niches(plan: Plan, fill: (path: Path2D, colour: string) => void, flameOf: (keeper: string) => Flame): void {
  const { lines } = plan.hall
  // Nothing stands before the great arch of a small hall.
  if (lines.gallery === null) return
  const byX = new Map<number, Soul>(plan.souls.map((s) => [s.seat.x, s]))
  for (const { x, w } of floorSeats(plan)) {
    const soul = byX.get(x), heat = soul?.flame === null || soul === undefined ? 0 : 0.24 + 0.76 * Math.ceil(soul.flame.full * HEATS) / HEATS, glass = soul === undefined ? '#2c0926' : GLASS[flameOf(soul.name)]
    const tall = Math.min(Math.max(w * 1.9, 150 * lines.s), lines.lip - lines.ceiling), apex = lines.lip - tall, spring = apex + Math.min(tall * 0.4, w * 0.85)
    fill(arch(x - w / 2 + 3, x + w / 2 - 3, lines.lip, spring, apex), mix('#2c0926', glass, heat * 0.55))
    if (heat > 0) fill(arch(x - w / 2 + 3 + w * 0.09, x + w / 2 - 3 - w * 0.09, lines.lip, spring + 6, apex + 15), mix('#3a0d32', glass, heat))
  }
}
