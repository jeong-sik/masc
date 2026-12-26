/** The flows, one under the other: busy ones in tall rows, the rest as words in the lines below. */

import type { SceneFlow } from '../scene'
import { amount, type Measure } from '../kit/words'
import { koreanFont, numberFont } from './type'

export interface Rect { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

export interface FlowRow extends Rect {
  readonly flow: SceneFlow
  readonly nameWidth: number
  /** Where its day is drawn: 48 cells of `step` pixels. */
  readonly graph: { readonly x: number; readonly step: number }
  readonly numberWidth: number
  /** How high its number may be. A word under the name makes the row higher, and not the number. */
  readonly numberHigh: number
}

export interface FlowChip extends Rect {
  readonly flow: SceneFlow
  /** 0 where there is room for its light only. */
  readonly nameWidth: number
}

export interface FlowColumn { readonly rows: readonly FlowRow[]; readonly chips: readonly FlowChip[] }

const LEAST_ROW = 25
/** A row that has something to say beside its name. */
const LEAST_WITH_NOTE = 34
const CHIP_H = 24
const CHIP_GAP = 12
const LIGHT_W = 13
/** What the tallest row should have beyond the least, before flows are given a row of their own. */
const GROWTH = 70
const FEW = 6
/** Names in the lines below are worth more than another row, until so few are left. */
const LEAST_ROWS = 4
const NAME_ROOMS = [150, 118, 84]

export const chipNumber = (flow: SceneFlow): string => flow.delivered === null ? '?' : flow.delivered === 0 ? '' : amount(flow.delivered)
/** Has to be said whatever room there is. */
export const mustSay = (flow: SceneFlow): string | null => flow.lost !== null ? flow.lost.why : flow.on ? null : '꺼짐'
/** The same where there is room for a word only. */
export const chipSays = (flow: SceneFlow): string => flow.lost !== null ? '못 받음' : flow.on ? '' : '꺼짐'

interface Chips { readonly chips: readonly FlowChip[]; readonly height: number }

/** The first `named` of them have their name and their number. The others are lights that say their name when they are pointed at. */
function chipsOf(flows: readonly SceneFlow[], width: number, room: number, named: number, measure: Measure): Chips {
  let x = 0, y = 0
  const chips = flows.map((flow, i): FlowChip => {
    const says = i < named, name = says ? Math.min(room, Math.ceil(measure(flow.name, koreanFont(12, 500))) + 1) : 0, number = says ? chipNumber(flow) : '', word = says ? chipSays(flow) : '', note = word === '' ? 0 : Math.ceil(measure(word, koreanFont(12, 500))) + 6
    const w = says ? Math.ceil(LIGHT_W + name + note + (number === '' ? 0 : measure(number, numberFont(12)) + 6)) : CHIP_H
    if (x > 0 && (x + w > width || i === named)) { x = 0; y += CHIP_H }
    const chip = { flow, x, y, w, h: CHIP_H, nameWidth: name }
    x += w + (says ? CHIP_GAP : 0)
    return chip
  })
  return { chips, height: flows.length === 0 ? 0 : y + CHIP_H }
}

/** Heights that grow with the root of what a flow brings, so that the third largest is still tall. */
function heightsOf(shares: readonly number[], leasts: readonly number[], room: number, tallest: number): readonly number[] {
  const roots = shares.map(Math.sqrt), sum = (of: readonly number[]) => of.reduce((a, b) => a + b, 0)
  const grow = sum(roots) === 0 ? 0 : Math.min(tallest - LEAST_ROW, (room - sum(leasts)) / sum(roots))
  return roots.map((root, i) => (leasts[i] ?? LEAST_ROW) + Math.max(0, grow) * root)
}

export function flowColumn(order: readonly SceneFlow[], weights: ReadonlyMap<string, number>, at: Rect, measure: Measure): FlowColumn {
  const { w, h } = at
  const busy = order.filter((f) => f.delivered !== 0), few = busy.length === 0 || order.length <= FEW
  const mayRow = few ? order : busy, silent = few ? [] : order.filter((f) => f.delivered === 0)
  const least = (flow: SceneFlow) => mustSay(flow) === null ? LEAST_ROW : LEAST_WITH_NOTE
  let count = 0, packed: Chips = { chips: [], height: 0 }
  const fits = (n: number, room: number, unnamed: number): Chips | null => {
    const rest = [...mayRow.slice(n), ...silent], next = chipsOf(rest, w, room, rest.length - unnamed, measure)
    return mayRow.slice(0, n).reduce((sum, f) => sum + least(f), 0) + Math.min(GROWTH, n * 12) + next.height + 12 <= h ? next : null
  }
  for (const room of NAME_ROOMS) {
    for (count = mayRow.length; count > 0; count--) { const next = fits(count, room, 0); if (next !== null) { packed = next; break } }
    if (count >= Math.min(LEAST_ROWS, mayRow.length)) break
  }
  // Too many for all their names: those that brought the least give theirs up.
  if (count < Math.min(LEAST_ROWS, mayRow.length)) {
    count = Math.min(LEAST_ROWS, mayRow.length)
    const all = order.length - count
    for (let unnamed = 1; unnamed <= all; unnamed++) { const next = fits(count, NAME_ROOMS.at(-1) ?? 0, unnamed); if (next !== null) { packed = next; break } }
    if (packed.chips.length === 0) packed = chipsOf([...mayRow.slice(count), ...silent], w, 0, 0, measure)
  }
  const shown = mayRow.slice(0, count), chipsTop = h - packed.height
  const most = Math.max(1, ...shown.map((f) => weights.get(f.id) ?? 0))
  // An unknown day is worth a middling row. In a day without any delivery all rows are equal.
  const quiet = shown.every((f) => (weights.get(f.id) ?? 0) === 0)
  const shares = shown.map((f) => quiet ? 0.4 : f.delivered === null ? 0.1 : (weights.get(f.id) ?? 0) / most)
  const room = chipsTop - (packed.height > 0 ? 8 : 0)
  // With few flows each is large: together they fill the column.
  const tallest = Math.max(Math.min(150, Math.max(84, h * 0.16)), count < FEW ? Math.min(230, h / (count + 0.7)) : 0)
  const heights = heightsOf(shares, shown.map(least), room, tallest)
  const spare = Math.max(0, room - heights.reduce((a, b) => a + b, 0)), gap = Math.min(count < 4 ? 130 : count < FEW ? 48 : 26, spare / Math.max(1, count))
  const step = w >= 430 ? 3 : 2, graphW = 48 * step, numberWidth = Math.floor(w * 0.335), nameWidth = Math.floor(w - graphW - numberWidth - 18)
  let y = at.y
  const rows = shown.map((flow, i): FlowRow => {
    const height = heights[i] ?? LEAST_ROW
    const row = { flow, x: at.x, y, w, h: height, nameWidth, graph: { x: at.x + nameWidth + 9, step }, numberWidth, numberHigh: height - least(flow) + LEAST_ROW }
    y += height + gap
    return row
  })
  // With room to spare the words follow the rows. They never leave a hole between.
  const chipsAt = Math.min(at.y + chipsTop, y + 14)
  return { rows, chips: packed.chips.map((c) => ({ ...c, x: c.x + at.x, y: c.y + chipsAt })) }
}
