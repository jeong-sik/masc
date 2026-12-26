/**
 * The modules of the rack: one for each flow, larger the more it carries.
 *
 * Order and sizes hold while the numbers move. They follow at the next tidying, or when a flow comes or goes.
 */

import type { SceneFlow } from '../scene'
import { clamp, type Rect } from './type'

/** `plate` is a line at the foot, for a flow that is off, carried nothing, or finds no room above. */
export type ModuleSize = 'xl' | 'l' | 'm' | 's' | 'half' | 'plate'

export interface Module extends Rect {
  readonly flow: SceneFlow
  readonly size: ModuleSize
  readonly jack: { readonly x: number; readonly y: number; readonly r: number }
  /** What a hand presses to turn the flow on or off. */
  readonly lever: Rect
  /** Height of the slot in which its cable runs to the edge of the rack. Null when the jack is at the edge. */
  readonly slot: number | null
}

export interface Rack extends Rect {
  readonly modules: readonly Module[]
  /** What is left of the rack: a loudspeaker. */
  readonly speaker: Rect | null
}

export interface HeldRack { readonly sizes: readonly (readonly [string, ModuleSize])[]; readonly laidAt: number }

const TIDY_EVERY_SEC = 600
const GAP = 6
const SLOT = 9
const HEIGHT: Readonly<Record<ModuleSize, number>> = { xl: 152, l: 96, m: 82, s: 68, half: 38, plate: 25 }
const STRETCH: Readonly<Record<ModuleSize, number>> = { xl: 1.45, l: 1.4, m: 1.35, s: 1.35, half: 1.12, plate: 1 }
const LOW: Readonly<Record<ModuleSize, number>> = { xl: 118, l: 78, m: 66, s: 58, half: 36, plate: 24 }
const NEXT: Readonly<Record<ModuleSize, ModuleSize>> = { xl: 'l', l: 'm', m: 's', s: 'half', half: 'plate', plate: 'plate' }
const JACK: Readonly<Record<ModuleSize, number>> = { xl: 19, l: 14, m: 13, s: 11, half: 7.5, plate: 6 }
/** So few flows share the rack, and each module is so many times higher than usual. */
const FEW = 4
const HIGHER = 1.7
/** So many flows never have to share a line, when they carry something. */
const ALWAYS_WHOLE = 5

/** The narrowest line at the foot that still has a lever and a jack beside each other. */
const NARROW_PLATE = 60

function across(size: ModuleSize, { w, h }: Rect, count: number): number {
  if (size !== 'plate') return size === 'half' ? 2 : 1
  const inOne = Math.floor(h * 0.8 / (LOW.plate + 3))
  return clamp(w >= 460 || count > 8 ? 3 : 2, Math.ceil(count / inOne), Math.max(3, Math.floor(w / NARROW_PLATE)))
}

function wished(flow: SceneFlow, rank: number, most: number): ModuleSize {
  const share = Math.sqrt((flow.delivered ?? 0) / Math.max(1, most))
  if (rank === 0 || share > 0.72) return 'xl'
  if (share > 0.42) return 'l'
  if (share > 0.3) return 'm'
  return share > 0.2 || rank < ALWAYS_WHOLE ? 's' : 'half'
}

/** The heights of all lines one under the other. */
function heightOf(sizes: readonly ModuleSize[], room: Rect, height: (size: ModuleSize) => number): number {
  const count = (size: ModuleSize) => sizes.filter((s) => s === size).length
  const lines = (size: ModuleSize) => Math.ceil(count(size) / across(size, room, count(size)))
  return (['xl', 'l', 'm', 's'] as const).reduce((all, size) => all + count(size) * (height(size) + GAP), 0)
    + lines('half') * (height('half') + SLOT) + lines('plate') * (height('plate') + 3)
}

function sizesFor(flows: readonly SceneFlow[], room: Rect): readonly (readonly [string, ModuleSize])[] {
  const carries = flows.some((f) => f.on && f.delivered !== 0), most = Math.max(0, ...flows.map((f) => f.delivered ?? 0))
  const quiet = (f: SceneFlow) => carries && ((!f.on && (f.delivered ?? 0) === 0) || f.delivered === 0)
  const sorted = [...flows].sort((a, b) => Number(quiet(a)) - Number(quiet(b)) || (b.delivered ?? 0) - (a.delivered ?? 0))
  const sizes: ModuleSize[] = sorted.map((f, i) => quiet(f) ? 'plate' : most === 0 ? (flows.length <= 8 ? 's' : 'half') : wished(f, i, most))
  const fits = () => heightOf(sizes, room, (s) => LOW[s] + (HEIGHT[s] - LOW[s]) * 0.4) <= room.h
  // The least busy give up room first, a step at a time, and the first keeps the largest module longest.
  for (const from of ['s', 'half', 'm', 'l', 's', 'half', 'xl', 'l', 'm', 's', 'half'] as const) {
    const keep = from === 's' || from === 'half' ? 2 : 1
    for (let i = sizes.length - 1; i >= keep && !fits(); i--) if (sizes[i] === from) sizes[i] = NEXT[from]
  }
  // A short rack may have no room for the two preferred modules either.
  // Move them to smaller formats before squeezing the rows. Only plain
  // plates can shrink further without taking space from a meter.
  for (let i = sizes.length - 1; i >= 0; i--) {
    let size = sizes[i]
    while (size !== undefined && size !== 'plate' && heightOf(sizes, room, s => LOW[s]) > room.h) {
      size = NEXT[size]
      sizes[i] = size
    }
  }
  return sorted.map((f, i): readonly [string, ModuleSize] => [f.id, sizes[i] ?? 'plate'])
}

function stillRight(held: HeldRack, flows: readonly SceneFlow[], room: Rect, unix: number, steady: boolean): boolean {
  const ids = new Set(flows.map((f) => f.id))
  if (held.sizes.length !== flows.length || held.sizes.some(([id]) => !ids.has(id))) return false
  if (steady || unix - held.laidAt < TIDY_EVERY_SEC) return true
  const now = new Map(sizesFor(flows, room)), of = new Map(flows.map((f) => [f.id, f.delivered ?? 0]))
  const passed = held.sizes.some(([id], i) => { const next = held.sizes[i + 1]; return next !== undefined && (of.get(next[0]) ?? 0) > (of.get(id) ?? 0) * 1.2 + 2 })
  return !passed && held.sizes.every(([id, size]) => now.get(id) === size)
}

function jackOf(at: Rect, size: ModuleSize): Module['jack'] {
  const r = JACK[size]
  if (size === 'half' || size === 'plate') return { x: at.x + at.w - r - 5, y: at.y + at.h / 2, r }
  return { x: at.x + at.w - r - 9, y: at.y + at.h - r - (size === 'xl' ? 16 : 7), r }
}

function leverOf(at: Rect, size: ModuleSize, jack: Module['jack']): Rect {
  if (size === 'plate') return { x: at.x, y: at.y + at.h / 2 - 7.5, w: 26, h: 15 }
  if (size === 'half') return { x: jack.x - jack.r - 20, y: at.y + (at.h - 26) / 2, w: 13, h: 26 }
  const w = size === 'xl' ? 44 : 34, h = size === 'xl' ? 24 : 18
  return { x: jack.x - jack.r - 12 - w, y: jack.y - h / 2, w, h }
}

export function rackOf(flows: readonly SceneFlow[] | null, outer: Rect, unix: number, before: HeldRack | null, steady: boolean): { readonly rack: Rack; readonly held: HeldRack } {
  const room: Rect = { x: outer.x + 12, y: outer.y + 12, w: outer.w - 23, h: outer.h - 24 }
  if (flows === null || flows.length === 0) return { rack: { ...outer, modules: [], speaker: room }, held: { sizes: [], laidAt: unix } }
  const held = before !== null && stillRight(before, flows, room, unix, steady) ? before : { sizes: sizesFor(flows, room), laidAt: unix }
  const byId = new Map(flows.map((f) => [f.id, f])), sizes = held.sizes.map(([, size]) => size)

  // One measure for how much every module is stretched or squeezed, so that the rack is full.
  const at = (u: number) => (size: ModuleSize) => u < 0 ? LOW[size] * (1 + u * 0.4) : u < 1 ? LOW[size] + (HEIGHT[size] - LOW[size]) * u : HEIGHT[size] * (1 + (STRETCH[size] * (flows.length <= FEW ? HIGHER : 1) - 1) * (u - 1))
  let low = sizes.every(size => size === 'plate') ? -2 : 0, high = 2
  for (let i = 0; i < 24; i++) { const u = (low + high) / 2; if (heightOf(sizes, room, at(u)) <= room.h + GAP) low = u; else high = u }
  const height = at(low)

  const modules: Module[] = []
  let y = room.y
  const place = (size: ModuleSize, from: number) => {
    const list = held.sizes.filter(([, s]) => s === size), n = across(size, room, list.length), gap = size === 'plate' ? 8 : GAP, w = (room.w - gap * (n - 1)) / n, h = height(size)
    let top = from
    list.forEach(([id], i) => {
      const flow = byId.get(id), column = i % n
      if (i > 0 && column === 0) top += h + (n === 1 ? GAP : size === 'half' ? SLOT : 3)
      if (flow === undefined) return
      const at: Rect = { x: room.x + column * (w + gap), y: top, w, h }, jack = jackOf(at, size)
      modules.push({ ...at, flow, size, jack, lever: leverOf(at, size, jack), slot: column === n - 1 ? null : top + h + (size === 'half' ? SLOT / 2 + 0.5 : 1.5) })
    })
    return list.length === 0 ? from : top + h + (n === 1 ? GAP : size === 'half' ? SLOT : 3)
  }
  for (const size of ['xl', 'l', 'm', 's', 'half'] as const) y = place(size, y)
  // The quiet ones lie at the foot.
  const quiet = sizes.filter((s) => s === 'plate').length, lines = Math.ceil(quiet / across('plate', room, quiet)), foot = room.y + room.h - lines * (height('plate') + 3) + 3
  place('plate', foot)
  const left = foot - GAP - y
  return { rack: { ...outer, modules, speaker: left >= 40 ? { x: room.x, y, w: room.w, h: clamp(0, left, room.h) } : null }, held }
}
