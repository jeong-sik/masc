/** A workspace of a few Keepers: each has a panel with its large face, its number and its own day, so that no wall stands empty. */

import type { Candle } from '../candle'
import type { SceneKeeper } from '../scene'
import { cssOf, FLAMES } from './colours'
import type { Rect } from './flow-rows'

/** So many Keepers at most have a panel. More of them make a wall. */
export const PANELS_MOST = 9
const GAP = 22
const WIDEST = 960
const HIGHEST = 420
/** A panel looks best when it is so much wider than high. */
const SHAPE = 1.7
const DAY_FROM = 168

export function panelsIn(area: Rect, count: number, centred: boolean): readonly Rect[] {
  let best = { columns: 1, w: 0, h: 0, worth: 0 }
  for (let columns = 1; columns <= count; columns++) {
    const rows = Math.ceil(count / columns), w = Math.min(WIDEST, (area.w - GAP * (columns - 1)) / columns), h = Math.min(HIGHEST, (area.h - GAP * (rows - 1)) / rows), worth = Math.min(w / SHAPE, h)
    if (worth > best.worth + 1) best = { columns, w, h, worth }
  }
  const { columns, w, h } = best, rows = Math.ceil(count / columns)
  const x0 = area.x + (centred ? (area.w - columns * w - (columns - 1) * GAP) / 2 : 0), y0 = area.y + (area.h - rows * h - (rows - 1) * GAP) * (centred ? 0.4 : 0.2)
  return Array.from({ length: count }, (_, i) => ({ x: x0 + (i % columns) * (w + GAP), y: y0 + Math.floor(i / columns) * (h + GAP), w, h }))
}

/** What stands over the day: the face and the words. */
export const upperOf = ({ h }: Rect): number => h < DAY_FROM ? h : h - Math.min(96, h * 0.27) - 12

export function dayOf(panel: Rect): Rect | null {
  const from = upperOf(panel)
  return from === panel.h ? null : { x: panel.x, y: panel.y + from + 12, w: panel.w, h: panel.h - from - 12 }
}

const DOT = 3

/** The turns of its day, in the light of its own flame. */
export function drawTurns(o: OffscreenCanvasRenderingContext2D, panel: Rect, { turns }: SceneKeeper, candle: Candle | null): void {
  const at = dayOf(panel)
  if (at === null || turns === null) return
  const slot = at.w / turns.length, columns = Math.max(1, Math.floor((slot - 1) / DOT)), rows = Math.floor(at.h / DOT) - 1, foot = Math.round(at.y + at.h), most = Math.max(4, ...turns.map((n) => n ?? 0))
  const [r, g, b] = FLAMES[candle?.flame ?? 'gold']
  const shades = Array.from({ length: rows }, (_, i) => { const t = 0.34 + 0.66 * (i + 1) / rows, white = Math.max(0, t - 0.8) * 160; return cssOf([Math.min(255, Math.round(r * t + white)), Math.min(255, Math.round(g * t + white)), Math.min(255, Math.round(b * t + white))]) })
  for (const [i, n] of turns.entries()) {
    if (n === null) continue
    const x = Math.round(at.x + i * slot), high = n === 0 ? 0 : Math.max(1, Math.round(n / most * rows))
    for (let column = 0; column < columns; column++) {
      o.fillStyle = 'rgb(58,48,43)'
      o.fillRect(x + column * DOT, foot - DOT, 2, 2)
      for (let j = 0; j < high; j++) { o.fillStyle = shades[j] ?? ''; o.fillRect(x + column * DOT, foot - (j + 2) * DOT, 2, 2) }
    }
  }
}
