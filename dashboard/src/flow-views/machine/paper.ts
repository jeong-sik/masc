/** The space and target of each question on the paper strip. */

import type { Pile } from '../kit/pile'
import { fitName, type Measure } from '../kit/words'
import type { SceneAsk } from '../scene'
import { clamp, keeperFont, textFont, type Rect } from './type'

export interface Slip extends Rect {
  readonly ask: SceneAsk
  readonly folded: boolean
  readonly face: number
}

export interface Paper {
  readonly body: Rect
  readonly strip: Rect | null
  readonly slips: readonly Slip[]
  /** Questions that have no slip of their own, folded on one. */
  readonly more: Pile | null
}

const LEAST_OPEN = 262
/** As wide as a face and the time below it. */
const FOLDED = 66, LEAST_FOLDED = 42

/** The strip is as long as `room`. The oldest questions lie open, and as many more as leave the others a face. */
export function paperOf(asks: readonly SceneAsk[], room: Rect, measure: Measure): Paper {
  const wide = clamp(70, room.h * 0.56, 92), body: Rect = { x: room.x, y: room.y, w: wide, h: room.h }
  if (asks.length === 0) return { body, strip: null, slips: [], more: null }
  const strip: Rect = { x: room.x + wide - 4, y: room.y + 7, w: room.w - wide + 4, h: room.h - 9 }
  let open = Math.min(asks.length, Math.floor(strip.w / LEAST_OPEN))
  while (open > 1 && open * LEAST_OPEN + (asks.length - open) * FOLDED > strip.w) open--
  const folded = asks.length - open
  const rest = strip.w - open * LEAST_OPEN
  const places = Math.min(folded, Math.max(1, Math.floor(rest / LEAST_FOLDED)))
  const narrow = places === 0 ? 0 : clamp(LEAST_FOLDED, rest / places, FOLDED)
  // Reserve an open column for each visible question before distributing spare
  // width. A very long prompt must not take the next question's entire column.
  const free = strip.w - places * narrow
  const minimum = open === 0 ? 0 : Math.min(LEAST_OPEN, free / open)
  const need = asks.slice(0, open).map(ask => measure(ask.text, textFont(17)))
  const all = need.reduce((sum, n) => sum + n, 0)
  const widths = need.map(n => minimum + (free - minimum * open) * (all > 0 ? n / all : 1 / open))
  let x = strip.x
  // Where there are more than places, the last place is for all that are left.
  const single = open + (folded > places ? places - 1 : folded)
  const slips = asks.slice(0, single).map((ask, i): Slip => {
    const w = widths[i] ?? narrow, face = i < open ? clamp(58, strip.h * 0.62, 104) : clamp(24, w - 10, 52)
    const at: Rect = { x, y: strip.y, w, h: strip.h }
    x += w
    return { ...at, ask, face, folded: i >= open }
  })
  return { body, strip, slips, more: single === asks.length ? null : { x, y: strip.y, w: narrow, h: strip.h, asks: asks.slice(single).map((ask) => ask.id) } }
}

export const askedBy = (name: string, room: number, measure: Measure) => fitName(name, room, { from: 15, to: 12 }, keeperFont, measure)
