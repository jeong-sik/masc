/** Where the mountains stand. A flow keeps its place and its width, and only its height follows how busy it is. */

import type { SceneFlow } from '../scene'
import { clamp } from './brush'
import { rockOf, type Rock } from './inks'
import { skylineOf, SPREAD } from './mountains'

export interface Room {
  readonly w: number
  readonly h: number
  /** How large everything is drawn: 1 on a sheet of 1670 by 950. */
  readonly k: number
  /** Where the mountains end in mist. */
  readonly foot: number
}

export interface Peak {
  readonly flow: SceneFlow
  readonly x: number
  readonly w: number
  readonly h: number
  readonly rock: Rock
  /** Where the sky begins above it. */
  readonly sky: (x: number) => number
}
export type HeldPeaks = ReadonlyMap<string, { readonly x: number; readonly w: number; readonly h: number }>

/** A height is drawn anew when it is this much out. */
const SLACK = 0.06
const LAP = 0.84
/** Under the scrolls, in parts of the width from the right, no mountain is higher than this part of the sky. */
const SCROLLS = 0.4
const LOW = 0.5
/** Fewer flows than this fill the sheet by standing taller, in the middle of it. */
export const FEW = 6

/** The least that a hand hits. */
export const HAND = 24
/** The mountain that is seen at a point: the lower ones stand in front of the higher. */
export const peakAt = (peaks: readonly Peak[], foot: number, x: number, y: number): Peak | undefined =>
  y > foot + 6 ? undefined : peaks.filter((p) => Math.abs(x - p.x) < Math.max(p.w, HAND) / 2 && y > Math.min(p.sky(x) - 3, foot - HAND)).at(-1)
/** Whether enough of it is seen to be pressed. */
function isSeen(peak: Peak, peaks: readonly Peak[], foot: number): boolean {
  const wide = Math.max(peak.w, HAND), across = Array.from({ length: Math.floor(wide / 4) }, (_, i) => peak.x - wide / 2 + i * 4 + 2)
  return across.filter((x) => peakAt(peaks, foot, x, Math.min(peak.sky(x) + 1, foot - 1)) === peak).length * 4 >= HAND / 2
}

/** Whether anything ran from it, waits or was lost, or it cannot be known. The others are stones on the shore. */
export const stands = (flow: SceneFlow): boolean => flow.delivered === null || flow.delivered > 0 || flow.lost !== null || (flow.waiting?.count ?? 0) > 0

/** Busiest first at the first filling, so that the low ones stand under the scrolls. */
export function ridgeOf(flows: readonly SceneFlow[], room: Room, held: HeldPeaks | null, head: number): { readonly peaks: readonly Peak[]; readonly held: HeldPeaks } {
  const { w: W, k, foot } = room, most = Math.max(1, ...flows.map((f) => f.delivered ?? 0)), tallest = foot * clamp((flows.length < FEW ? 0.68 : 0.56) + 0.1 * Math.log10(most + 1), 0.5, 0.905)
  const heightOf = (f: SceneFlow) => f.delivered === null ? foot * 0.34 : f.delivered === 0 ? foot * 0.2 : Math.max(24 * k, tallest * (f.delivered / most) ** 0.42)
  const seats = new Map<string, { readonly x: number; readonly w: number; readonly h: number }>()
  const lowAt = (x: number, h: number) => x > W * (1 - SCROLLS) ? Math.min(h, foot * LOW) : h

  const known = flows.filter((f) => held?.has(f.id) === true)
  if (held === null || known.length === 0) {
    const all = [...flows].sort((a, b) => heightOf(b) - heightOf(a) || (a.id < b.id ? -1 : 1)), widths = all.map((f) => Math.max(40 * k, SPREAD[rockOf(f.tint)] * heightOf(f)))
    const margin = W * 0.055, first = widths[0] ?? 0, sum = widths.reduce((a, b) => a + b * LAP, 0), narrow = Math.min(1, (W - 2 * margin) / sum)
    // The count of those at work stands in the corner, before the highest one.
    const start = clamp(head + 14 - first * narrow * 0.3, margin, W * 0.25), wide = W - margin - start, squeeze = Math.min(1, wide / sum), high = all.reduce((a, f) => a + heightOf(f), 0), left = Math.max(0, wide - sum), spare = all.length < FEW ? Math.min(left, sum * 0.7) : left
    let x = start + (left - spare) * 0.4
    for (const [i, f] of all.entries()) {
      const full = widths[i] ?? 0, step = full * LAP * squeeze, w = full * Math.max(squeeze, Math.min(1, squeeze * 1.35))
      seats.set(f.id, { x: x + step / 2, w, h: lowAt(x + step / 2, heightOf(f)) })
      // The higher it is, the more room its name and number need beside it.
      x += step + spare * heightOf(f) / high
    }
  } else for (const f of flows) {
    const was = held.get(f.id)
    if (was !== undefined) {
      const h = lowAt(was.x, heightOf(f))
      seats.set(f.id, Math.abs(h - was.h) > was.h * SLACK ? { ...was, h } : was)
      continue
    }
    // Who comes later stands where the ridge is thinnest.
    const h = heightOf(f), w = Math.max(40 * k, SPREAD[rockOf(f.tint)] * h), others = [...held.values()]
    let best = { x: W / 2, cost: Infinity }
    for (let x = W * 0.06 + w / 2; x < W * 0.94 - w / 2; x += 16) {
      const cost = others.reduce((sum, o) => sum + Math.max(0, (o.w + w) / 2 - Math.abs(o.x - x)) * (1 + o.h / foot), 0)
      if (cost < best.cost) best = { x, cost }
    }
    seats.set(f.id, { x: best.x, w, h: lowAt(best.x, h) })
  }
  // The high ones stand behind.
  const peaks = flows.flatMap((flow) => { const seat = seats.get(flow.id); if (seat === undefined) return []; const rock = rockOf(flow.tint); return [{ flow, ...seat, rock, sky: skylineOf({ ...seat, foot, rock, seed: flow.id }) }] }).sort((a, b) => b.h - a.h)
  // One that comes to a full ridge can hide another. Then all of them are given a new place.
  if (known.length > 0 && known.length < flows.length && !peaks.every((p) => isSeen(p, peaks, foot))) return ridgeOf(flows, room, null, head)
  return { peaks, held: seats }
}
