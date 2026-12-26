/** Where the panes of the window stand: one for each flow while there is room, and small quarries at the foot for the others. */

import type { SceneFlow } from '../scene'
import { amount, fitLines, type Measure } from '../kit/words'
import { FACE } from './fonts'
import { footOf, type Foot } from './foot'

export interface Rect { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

/** How the light stands behind a flow: what it brought is counted, or not known, or nothing today, or it is switched off. */
export type Glow = 'lit' | 'unknown' | 'quiet' | 'off'

export const glowOf = (flow: SceneFlow): Glow => !flow.on ? 'off' : flow.delivered === null ? 'unknown' : flow.delivered === 0 ? 'quiet' : 'lit'

export interface Pane {
  readonly flow: SceneFlow
  readonly glow: Glow
  readonly y: number
  readonly h: number
  /** Middle of its words. */
  readonly cy: number
  readonly word: { readonly size: number; readonly lines: readonly string[] }
  readonly number: { readonly size: number; readonly text: string; readonly width: number }
  /** From the left of the window: where the lead runs between the name and the number. */
  readonly cut: number
}

export interface WindowPlan extends Rect {
  /** Height of the pointed part. */
  readonly shoulder: number
  readonly rose: { readonly x: number; readonly y: number; readonly r: number }
  readonly panes: readonly Pane[]
  readonly foot: Foot | null
}

/** What stays while the numbers move: an order and heights that follow only when they are clearly wrong. */
export interface HeldPanes { readonly order: readonly string[]; readonly heights: ReadonlyMap<string, number> }

const GAP = 5
const LEAST = 34
const LEAST_CROWDED = 28
/** Flows that brought nothing get panes only while the busy ones keep this much each. */
const AT_EASE = 56
export const EDGE_GLASS = 25
/** The words of the first pane stand under the rose. */
const UNDER_ROSE = 62
/** Two neighbours change places when the lower one passed the upper by this much. */
const CLEARLY_MORE = 1.2
const CLEARLY_OTHER_HEIGHT = 0.16
/** A quiet flow leaves the foot for a pane of its own at so many deliveries: one alone would cut the whole window anew. */
const EARNS_PANE = 5

function orderOf(flows: readonly SceneFlow[], held: readonly string[]): SceneFlow[] {
  const at = new Map(held.map((id, i) => [id, i]))
  const kept = flows.filter((f) => at.has(f.id)).sort((a, b) => (at.get(a.id) ?? 0) - (at.get(b.id) ?? 0))
  for (const flow of flows) {
    if (at.has(flow.id)) continue
    const below = kept.findIndex((f) => (f.delivered ?? 0) < (flow.delivered ?? 0))
    kept.splice(below < 0 ? kept.length : below, 0, flow)
  }
  for (let end = kept.length - 1; end > 0; end--) {
    for (let i = 0; i < end; i++) {
      const upper = kept[i], lower = kept[i + 1]
      if (upper !== undefined && lower !== undefined && (lower.delivered ?? 0) > (upper.delivered ?? 0) * CLEARLY_MORE) {
        kept[i] = lower
        kept[i + 1] = upper
      }
    }
  }
  return kept
}

/** Heights that fill `room`: a pane is as tall as its flow is busy, and never too low for its name. */
function heightsFor(flows: readonly SceneFlow[], room: number, first: number, least: number): number[] {
  const height = (unit: number) => flows.map((f, i) => Math.max(i === 0 ? first : least, 25 + unit * (f.delivered ?? 0) ** 0.57))
  const sum = (list: readonly number[]) => list.reduce((a, b) => a + b, 0)
  let low = 0, high = room
  for (let i = 0; i < 48; i++) {
    const middle = (low + high) / 2
    if (sum(height(middle)) > room) high = middle
    else low = middle
  }
  const found = height(low), left = (room - sum(found)) / Math.max(1, flows.length)
  return found.map((h) => h + left)
}

export function windowPlan(flows: readonly SceneFlow[], room: Rect, held: HeldPanes | null, measure: Measure): { readonly plan: WindowPlan; readonly held: HeldPanes } {
  const scale = Math.min(1, room.w / 300)
  const rose = { x: room.w / 2, y: 83 * scale, r: 49 * scale }
  const shoulder = Math.min(210 * scale, room.h * 0.6)
  const by = (those: readonly SceneFlow[]) => orderOf(those, held?.order ?? [])
  // Who has a pane keeps it, dark, while it is switched off. Who is at the foot stays there until it is worth a cut.
  const isBusy = (flow: SceneFlow) => {
    const glow = glowOf(flow)
    if (held?.heights.has(flow.id) === true) return glow !== 'quiet'
    if (glow === 'lit' && held?.order.includes(flow.id) === true) return (flow.delivered ?? 0) >= EARNS_PANE
    return glow === 'lit' || glow === 'unknown'
  }
  const rest = flows.filter((f) => !isBusy(f))
  const busy = by(flows.filter(isBusy)), idle = [...by(rest.filter((f) => f.on)), ...by(rest.filter((f) => !f.on))]
  const first = rose.y + rose.r + 10 + UNDER_ROSE * scale

  /** Who has a pane when `idles` of those without light have one, and what is left for the foot. */
  const split = (busies: number, idles: number) => {
    const over = busy.slice(busies), foot = footOf(over, idle.slice(idles), room.w, measure)
    const shown = [...busy.slice(0, busies), ...idle.slice(0, idles)], left = room.h - (foot === null ? 0 : foot.h + GAP) - Math.max(0, shown.length - 1) * GAP
    return { shown, foot, left }
  }
  let least = LEAST, busies = busy.length, idles = idle.length
  let now = split(busies, idles)
  const eased = () => first + (busies === 0 ? 0 : (busies - 1) * AT_EASE) + (idles - (busies === 0 ? 1 : 0)) * LEAST <= now.left
  while (idles > 0 && !eased()) now = split(busies, --idles)
  const fits = () => first + (busies - 1) * least <= now.left
  if (busies > 1 && !fits()) least = LEAST_CROWDED
  while (busies > 1 && !fits()) now = split(--busies, idles)
  const { shown, foot } = now, count = shown.length
  const height = now.left + (count === 0 && foot !== null ? GAP : 0)
  const wanted = count === 0 ? [] : heightsFor(shown, height, first, least)
  const stays = held !== null && held.heights.size === count && shown.every((f, i) => {
    const was = held.heights.get(f.id), want = wanted[i]
    return was !== undefined && want !== undefined && Math.abs(want - was) <= Math.max(5, was * CLEARLY_OTHER_HEIGHT)
  }) && Math.abs([...held.heights.values()].reduce((a, b) => a + b, 0) - height) < 1
  const heights = stays ? held.heights : new Map(shown.map((f, i) => [f.id, wanted[i] ?? least]))

  let y = 0
  const panes = shown.map((flow, i): Pane => {
    const h = heights.get(flow.id) ?? least
    const pane = paneOf(flow, y, h, i === 0 ? rose.y + rose.r + 10 : null, room.w, measure)
    y += h + GAP
    return pane
  })
  return {
    plan: { ...room, shoulder, rose, panes, foot: foot === null ? null : { ...foot, y: panes.length === 0 ? room.h - foot.h : y } },
    held: { order: [...busy, ...idle].map((f) => f.id), heights },
  }
}

/** The words of a pane. The first pane has the rose above them. */
function paneOf(flow: SceneFlow, y: number, h: number, below: number | null, width: number, measure: Measure): Pane {
  const room = below === null ? h : Math.min(h - below, 110)
  const glow = glowOf(flow), said = glow === 'off' ? '꺼짐' : flow.delivered === null ? '모름' : null
  const text = said ?? amount(flow.delivered ?? 0)
  const digits = said !== null ? 15 : Math.min(80 * width / 300, Math.max(22, room * (below === null ? 0.56 : 0.86)))
  const most = width * 0.56
  const natural = measure(text, `700 ${digits}px ${FACE.number}`), right = EDGE_GLASS + 11
  const wordFrom = Math.min(26, Math.max(15, 9 + h * 0.125)) * Math.min(1, width / 270)
  const wordBeside = (number: number) => fitLines(flow.name, width - right - number - 26 - 18, { from: wordFrom, to: 12 }, room >= 34 ? 2 : 1, (size) => `800 ${size}px ${FACE.korean}`, measure)
  // A long name takes room from a large number: a little to stay on one line, more to stay whole.
  const attempt = (share: number) => {
    const numberWidth = Math.min(natural, most) * share
    return { share, numberWidth, word: wordBeside(numberWidth) }
  }
  const tries = [attempt(1), ...[0.8, 0.62, 0.48].filter((share) => digits * share >= 22).map(attempt)]
  const whole = tries.filter(({ word }) => !word.lines.some((line) => line.endsWith('…')))
  const { numberWidth, word: fitted } = whole.find(({ share, word }) => share >= 0.8 && word.lines.length === 1) ?? whole[0] ?? tries.at(-1) ?? attempt(1)
  const word = fitted.lines.length === 1 ? fitted : { ...fitted, size: Math.min(fitted.size, (room - 8) / 2.15) }
  const size = digits * numberWidth / natural
  const wordWidth = Math.max(...word.lines.map((line) => measure(line, `800 ${word.size}px ${FACE.korean}`)))
  return {
    flow, glow, y, h, word,
    cy: below === null ? y + h / 2 : y + h - room / 2 - 2,
    number: { size, text, width: numberWidth },
    cut: (26 + wordWidth + width - right - numberWidth) / 2,
  }
}
