/**
 * The places of the wall, from the top: who rests beside the busiest flow, the big ones, others who rest, the gauges,
 * and more who rest. Heights come from the room there is, and stay until the wall is laid out anew.
 */

import type { Measure } from '../kit/words'
import type { Rect } from './flow-rows'
import { numberFont } from './type'

export interface Wall {
  readonly area: Rect
  /** Three, or as many as there are big ones when these have the wall for themselves. */
  readonly big: readonly Rect[]
  /** Column by column. The first column stands next to the lines. */
  readonly cells: readonly Rect[]
  readonly first: readonly Rect[]
  readonly others: readonly Rect[]
  readonly asleep: readonly Rect[]
  /** The sleepers have the free part of the wall, with room for their names. */
  readonly dorm: boolean
  /** So few Keepers that each has a panel: they are the big ones. */
  readonly panels: boolean
}

export const EMPTY_WALL = { cells: [], first: [], others: [], asleep: [], dorm: false } as const

export interface Wants {
  readonly big: number
  readonly cells: number
  readonly first: readonly string[]
  readonly others: readonly string[]
  readonly asleep: number
}

const clamp = (low: number, value: number, high: number) => Math.min(high, Math.max(low, value))
const REST_LEAST = 62
const BIG_LEAST = 106
const GAP = 13
const SLOT_MOST = 158
const SLOT_LEAST = 74

const slotOf = (name: string, measure: Measure) => clamp(SLOT_LEAST, measure(name, numberFont(12, 400)) + 16, SLOT_MOST)

/** Fills rows with names in their order. Each row holds as many as fit. */
function rowsOfSlots(names: readonly string[], width: number, most: number, measure: Measure): number[][] {
  const rows: number[][] = [[]]
  let used = 0
  for (const name of names) {
    const w = slotOf(name, measure)
    if (used + w > width) {
      if (rows.length === most) return rows
      rows.push([])
      used = 0
    }
    rows.at(-1)?.push(w)
    used += w
  }
  return rows
}

/** `others` is how many rows of resting ones there may be, `least` how low a gauge may get. */
const TRIES = [{ others: 2, least: 46 }, { others: 1, least: 42 }, { others: 2, least: 36 }, { others: 1, least: 35 }, { others: 1, least: 27 }, { others: 0, least: 27 }] as const
const widthFor = (height: number) => height >= 42 ? 236 : height >= 35 ? 196 : 156

function gridFor(count: number, width: number, room: number, least: number): { readonly columns: number; readonly rows: number } | null {
  if (count === 0) return { columns: 0, rows: 0 }
  for (let columns = width >= 700 ? 3 : 2; columns <= 8 && width / columns >= widthFor(least); columns++) {
    const rows = Math.ceil(count / columns)
    if (rows * least <= room) return { columns, rows }
  }
  return null
}

/** How many Keepers have a place in each part, before anybody stands in it. */
export interface Shape { readonly columns: number; readonly rows: number; readonly first: number; readonly otherRows: readonly number[] }

export function shapeOf(area: Rect, wants: Wants, measure: Measure): Shape {
  const { w, h } = area, first = wants.first.length === 0 ? 0 : rowsOfSlots(wants.first, w, 1, measure)[0]?.length ?? 0
  const big = wants.big > 0 ? BIG_LEAST + GAP : 0
  let last: Shape = { columns: 0, rows: 0, first, otherRows: [] }
  for (const { others, least } of TRIES) {
    const otherRows = wants.others.length === 0 || others === 0 ? [] : rowsOfSlots(wants.others, w, others, measure).map((r) => r.length)
    const room = h - big - (first > 0 ? REST_LEAST + GAP : 0) - otherRows.length * (REST_LEAST + GAP)
    const grid = gridFor(wants.cells, w, room, least)
    if (grid !== null) return { ...grid, first, otherRows }
    const columns = Math.max(1, Math.floor(w / widthFor(least)))
    last = { columns, rows: Math.max(1, Math.floor(room / least)), first, otherRows }
  }
  return last
}

/** Widths that fill the row, so that the faces stand evenly. */
function slotsIn(names: readonly (string | null)[], y: number, height: number, area: Rect, measure: Measure): readonly Rect[] {
  const widths = names.map((name) => name === null ? SLOT_LEAST : slotOf(name, measure)), sum = widths.reduce((a, b) => a + b, 0)
  const grow = Math.min(area.w / Math.max(1, sum), (names.length < 5 ? 1.25 : 1.7) * (height > 120 ? 1.5 : 1))
  let x = area.x
  return widths.map((width) => { const w = width * grow, slot = { x, y, w, h: height }; x += w; return slot })
}

/** `foot` is where sleepers lie when the wall has no room for them. */
export function wallOf(area: Rect, foot: Rect, wants: Wants, shape: Shape, first: readonly (string | null)[], others: readonly (string | null)[], measure: Measure): Wall {
  const { columns, rows, otherRows } = shape, { h, w } = area
  const alone = wants.cells === 0 && first.length === 0 && others.length === 0
  interface Band { readonly kind: 'first' | 'big' | 'cells' | 'others'; readonly least: number; readonly good: number; readonly most: number; readonly index: number }
  const rest = (kind: 'first' | 'others', index: number, good: number): Band => ({ kind, index, least: REST_LEAST, good, most: good * 1.3 })
  const bands: Band[] = []
  if (first.length > 0) bands.push(rest('first', 0, clamp(REST_LEAST, h * 0.132, 100)))
  if (wants.big > 0) bands.push({ kind: 'big', index: 0, least: BIG_LEAST, good: clamp(BIG_LEAST, h * 0.196, 160), most: alone ? Math.min(280, h * 0.6) : clamp(BIG_LEAST, h * 0.3, 210) })
  if (otherRows.length > 0) bands.push(rest('others', 0, clamp(REST_LEAST, h * 0.112, 90)))
  if (rows > 0) bands.push({ kind: 'cells', index: 0, least: Math.min(rows * 27, h), good: rows * clamp(27, h * 0.082, 62), most: rows * 78 })
  if (otherRows.length > 1) bands.push(rest('others', 1, clamp(REST_LEAST, h * 0.112, 90)))

  const gaps = GAP * Math.max(0, bands.length - 1), sum = (of: (b: Band) => number) => bands.reduce((a, b) => a + of(b), 0)
  const free = h - gaps - sum((b) => b.good), dorm = wants.asleep > 0 && free >= 116
  const room = h - gaps, between = (low: number, high: number) => high <= low ? 0 : clamp(0, (room - low) / (high - low), 1)
  const tight = between(sum((b) => b.least), sum((b) => b.good)), loose = dorm ? Math.min(0.35, between(sum((b) => b.good), sum((b) => b.most))) : between(sum((b) => b.good), sum((b) => b.most))
  const heights = bands.map((b) => tight < 1 ? b.least + (b.good - b.least) * tight : b.good + (b.most - b.good) * loose)
  const left = Math.max(0, h - gaps - heights.reduce((a, b) => a + b, 0)), gap = GAP + (dorm ? 0 : Math.min(26, left / Math.max(1, bands.length)))

  let y = area.y + (alone && !dorm ? left * 0.45 : 0), at = 0
  const made: { big: Rect[]; cells: Rect[]; first: readonly Rect[]; others: Rect[] } = { big: [], cells: [], first: [], others: [] }
  bands.forEach(({ kind, index }, i) => {
    const height = heights[i] ?? 0
    if (kind === 'big') {
      const across = alone ? wants.big : 3, width = Math.min(w / across, alone ? 760 : w), x0 = alone ? area.x + Math.max(0, (w - width * across) / 2) : area.x
      made.big = Array.from({ length: across }, (_, n) => ({ x: x0 + n * width, y, w: width - 14, h: height }))
    } else if (kind === 'cells') {
      const cw = w / columns, ch = height / rows
      made.cells = Array.from({ length: columns * rows }, (_, n) => ({ x: area.x + Math.floor(n / rows) * cw, y: y + (n % rows) * ch, w: cw - (columns > 3 ? 12 : 18), h: ch }))
    } else if (kind === 'first') made.first = slotsIn(first, y, height, area, measure)
    else {
      const count = otherRows[index] ?? 0
      made.others.push(...slotsIn(others.slice(at, at + count), y, height, area, measure))
      at += count
    }
    y += height + gap
  })
  const asleep = dorm ? dormOf({ x: area.x, y: y + (bands.length > 0 ? 8 : 0), w, h: area.y + h - y - (bands.length > 0 ? 8 : 0) }, wants.asleep) : bedsOf(foot, wants.asleep)
  return { area, ...made, asleep, dorm, panels: false }
}

/** Faces side by side, over each other when there are many. */
export function bedsOf(foot: Rect, count: number): readonly Rect[] {
  if (count === 0) return []
  const rows = Math.max(1, Math.min(Math.floor(foot.h / 24), Math.ceil(count * 22 / foot.w))), across = Math.ceil(count / rows)
  const high = foot.h / rows, step = Math.min(high, foot.w / across), size = Math.min(high - 1, step * 1.9)
  return Array.from({ length: count }, (_, i) => ({ x: foot.x + (i % across) * step, y: foot.y + Math.floor(i / across) * high + (high - size) / 2, w: size, h: size }))
}

const BED_MOST = 132
function dormOf(area: Rect, count: number): readonly Rect[] {
  let pitch = BED_MOST
  for (; pitch > 30; pitch -= 2) if (Math.ceil(count / Math.floor(area.w / pitch)) * pitch * 0.9 <= area.h) break
  const across = Math.max(1, Math.floor(area.w / pitch)), w = Math.min(area.w / across, pitch * 1.2), h = Math.min(pitch * 1.16, area.h / Math.ceil(count / across))
  return Array.from({ length: count }, (_, i) => ({ x: area.x + (i % across) * w, y: area.y + Math.floor(i / across) * h, w, h }))
}
