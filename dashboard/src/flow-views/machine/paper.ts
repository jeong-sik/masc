/** The questions on the paper strip: how long each slip is, and in what size its words fit. */

import type { Pile } from '../kit/pile'
import { fitName, type Measure } from '../kit/words'
import type { SceneAsk } from '../scene'
import { clamp, keeperFont, textFont, type Rect } from './type'

export interface Slip extends Rect {
  readonly ask: SceneAsk
  /** Null for a slip that is folded to the face of who asks. */
  readonly words: { readonly size: number; readonly lines: number } | null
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
const SIZES = [23, 21, 19, 17, 16, 15]

/** The strip is as long as `room`. The oldest questions lie open, and as many more as leave the others a face. */
export function paperOf(asks: readonly SceneAsk[], room: Rect, measure: Measure): Paper {
  const wide = clamp(70, room.h * 0.56, 92), body: Rect = { x: room.x, y: room.y, w: wide, h: room.h }
  if (asks.length === 0) return { body, strip: null, slips: [], more: null }
  const strip: Rect = { x: room.x + wide - 4, y: room.y + 7, w: room.w - wide + 4, h: room.h - 9 }
  let open = Math.min(asks.length, Math.floor(strip.w / LEAST_OPEN))
  while (open > 1 && open * LEAST_OPEN + (asks.length - open) * FOLDED > strip.w) open--
  const folded = asks.length - open, places = Math.min(folded, Math.max(1, Math.floor((strip.w - LEAST_OPEN) / LEAST_FOLDED))), narrow = places === 0 ? 0 : clamp(LEAST_FOLDED, (strip.w - LEAST_OPEN) / places, FOLDED)
  // A longer question gets a longer piece of the strip.
  const need = asks.slice(0, open).map((a) => clamp(90, measure(a.text, textFont(17)), 900) + 260), all = need.reduce((sum, n) => sum + n, 0), free = strip.w - places * narrow
  let x = strip.x
  // Where there are more than places, the last place is for all that are left.
  const single = open + (folded > places ? places - 1 : folded)
  const slips = asks.slice(0, single).map((ask, i): Slip => {
    const w = i < open ? free * (need[i] ?? 1) / all : narrow, face = i < open ? clamp(58, strip.h * 0.62, 104) : clamp(24, w - 10, 52)
    const at: Rect = { x, y: strip.y, w, h: strip.h }
    x += w
    return { ...at, ask, face, words: i < open ? wordsIn(ask.text, w - face - 46, strip.h * 0.66, measure) : null }
  })
  return { body, strip, slips, more: single === asks.length ? null : { x, y: strip.y, w: narrow, h: strip.h, asks: asks.slice(single).map((ask) => ask.id) } }
}

function wordsIn(text: string, w: number, h: number, measure: Measure): { readonly size: number; readonly lines: number } {
  for (const size of SIZES) {
    const lines = Math.floor(h / (size * 1.32))
    if (lines * w >= measure(text, textFont(size)) * 0.94 * 1.12 + w * 0.35) return { size, lines }
  }
  return { size: 15, lines: Math.max(1, Math.floor(h / (15 * 1.32))) }
}

export const askedBy = (name: string, room: number, measure: Measure) => fitName(name, room, { from: 15, to: 12 }, keeperFont, measure)
