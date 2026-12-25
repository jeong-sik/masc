/**
 * The day as a skyline: one block of houses for each half hour, built of dots.
 *
 * A count for a half hour says nothing about the minutes in it, so no dot stands for a moment. What is known gives the
 * block its shape: its busiest flow is the ground of it, and every other flow builds on the lowest place it finds, as
 * broad as it reached Keepers in that half hour. Work for one Keeper is a tower, work for many a hall.
 */

import { hashOf } from '../kit/seeds'
import type { SceneFlow } from '../scene'
import { DAY_SLOTS } from '../scene'

/** The dots of one flow in one column, from `from` upwards. */
export interface Run {
  readonly flow: string
  readonly tint: number
  readonly slot: number
  readonly column: number
  readonly from: number
  readonly dots: number
  /** A layer too thin to have a shape: it glows as a whole. */
  readonly spark: boolean
}

export interface Skyline {
  readonly runs: readonly Run[]
  /** Columns in a half hour. */
  readonly columns: number
  /** Whether anything is known of a half hour. */
  readonly known: readonly boolean[]
  readonly perDelivery: number
  /** Half hours that brought more than their block can show, with their number. */
  readonly cut: readonly { readonly slot: number; readonly total: number }[]
}

/** Dots for a delivery when there is room for them. */
const DOTS = 9
/** A flow with less of the day than this is a spark on the roofs and not a storey. */
const SPARK = 0.075
/** The scale stays until this much of the room is wasted. */
const SHRINKS_BELOW = 0.62
/** A half hour may stand this far over the usual ones before it is cut off. */
const OUTLIER = 3.2
/** Until a half hour brings this much there is always room for it. */
const ALWAYS_FITS = 40
const CUT_BELOW = 0.97

const middle = (values: readonly number[]) => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)] ?? 0

interface Storey { readonly flow: SceneFlow; readonly count: number; readonly spark: boolean }

/** How many columns a flow builds on: three for one Keeper, and two more for each other one it reached. */
function breadth({ receivers }: SceneFlow, slot: number, columns: number): number {
  const reached = receivers.reduce((sum, { end, day, delivered }) => sum + ((day === null ? delivered : day[slot]) === 0 ? 0 : end.keepers.length), 0)
  return Math.min(columns, 1 + 2 * Math.max(1, reached))
}

/** Lets dots fall on some columns: the lowest fill up first, and those left over make a roof in the middle. */
function pour(heights: number[], start: number, width: number, dots: number): void {
  const mid = start + (width - 1) / 2, own = Array.from({ length: width }, (_, i) => start + i).sort((a, b) => Math.abs(a - mid) - Math.abs(b - mid) || a - b)
  const heightOf = (column: number) => heights[column] ?? 0
  for (let left = dots; left > 0;) {
    const low = Math.min(...own.map(heightOf)), lowest = own.filter((c) => heightOf(c) === low)
    const rise = Math.min(Math.floor(left / lowest.length), Math.min(...own.map(heightOf).filter((h) => h > low)) - low)
    const grown = rise > 0 ? lowest : lowest.slice(0, left)
    for (const column of grown) heights[column] = low + Math.max(1, rise)
    left -= grown.length * Math.max(1, rise)
  }
}

/** One half hour, storey on storey. */
function build(storeys: readonly Storey[], slot: number, columns: number, scale: number): { readonly runs: readonly Run[]; readonly top: number } {
  const heights = Array.from({ length: columns }, () => 0)
  const runs = storeys.flatMap(({ flow, count, spark }, i): Run[] => {
    const width = i === 0 ? columns : breadth(flow, slot, columns), starts = Array.from({ length: columns - width + 1 }, (_, start) => start), wished = hashOf(flow.id) % starts.length
    const ground = (start: number) => heights.slice(start, start + width).reduce((a, b) => a + b, 0)
    const start = starts.sort((a, b) => ground(a) - ground(b) || Math.abs(a - wished) - Math.abs(b - wished))[0] ?? 0, before = [...heights]
    pour(heights, start, width, Math.max(1, Math.round(count * scale)))
    return heights.flatMap((height, column) => { const from = before[column] ?? 0; return height > from ? [{ flow: flow.id, tint: flow.tint, slot, column, from, dots: height - from, spark }] : [] })
  })
  return { runs, top: Math.max(...heights) }
}

/** `room` says how many dots high each half hour may stand. `held` is the last scale. */
export function skylineOf(flows: readonly SceneFlow[], columns: number, room: readonly number[], held: number | null): Skyline {
  const days = flows.flatMap((flow) => flow.day === null ? [] : [{ flow, day: flow.day, sum: flow.day.reduce<number>((a, b) => a + (b ?? 0), 0) }]).sort((a, b) => b.sum - a.sum || a.flow.id.localeCompare(b.flow.id))
  const all = days.reduce((a, { sum }) => a + sum, 0)
  const slots = Array.from({ length: DAY_SLOTS }, (_, slot) => {
    const storeys = days.flatMap(({ flow, day, sum }): Storey[] => { const count = day[slot] ?? 0; return count === 0 ? [] : [{ flow, count, spark: sum < all * SPARK }] })
    return { slot, storeys, total: storeys.reduce((sum, { count }) => sum + count, 0), room: room[slot] ?? 0 }
  })
  const usual = middle(slots.flatMap(({ total }) => total > 0 ? [total] : [])), most = Math.max(ALWAYS_FITS, usual * OUTLIER)
  /** The largest scale up to this one with which a half hour stays in its room. */
  const fitting = ({ storeys, slot, room: high }: (typeof slots)[number], scale: number): number => {
    let fits = scale
    // Each storey has a dot at least, so a very low room may stay too low.
    for (let tries = 0; tries < 12; tries++) {
      const { top } = build(storeys, slot, columns, fits)
      if (top <= high) break
      fits *= Math.min(0.97, high / top)
    }
    return fits
  }
  const possible = slots.reduce((scale, at) => { const share = Math.min(1, most / Math.max(1, at.total)); return Math.min(scale, fitting(at, scale * share) / share) }, DOTS)
  const perDelivery = held !== null && held <= possible && held >= possible * SHRINKS_BELOW ? held : possible

  const built = slots.map((at) => { const scale = fitting(at, perDelivery); return { ...at, cut: scale < perDelivery * CUT_BELOW, runs: build(at.storeys, at.slot, columns, scale).runs } })
  return {
    runs: built.flatMap(({ runs, room: high }) => runs.filter((r) => r.from < high).map((r) => ({ ...r, dots: Math.min(r.dots, high - r.from) }))),
    columns, perDelivery,
    known: slots.map(({ slot }) => days.some(({ day }) => (day[slot] ?? null) !== null)),
    // One that has more than there is room for keeps its shape, and says its number.
    cut: built.flatMap(({ slot, total, cut }) => cut ? [{ slot, total }] : []),
  }
}
