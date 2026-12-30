// Which sides of a box can be seen. Styles tell what holds a box, and not what
// lies behind it or over it, so the picture without letters is asked.
import { distance } from '../colour.ts'
import type { Box } from './boxes.ts'
import { colourAt } from './ink.ts'
import type { Pixels } from './png.ts'
import { LEFT, RIGHT, type Side, type Span, TOP } from './reading.ts'
import { ALMOST } from './whose.ts'

/** Whether a side can be seen along this stretch of it: by its line, or by where the fill of the box ends. */
export type ShowsSide = (box: Box, side: Side, stretch: Span) => boolean

export const sidesIn = (bare: Pixels, scale: number): ShowsSide => ({ x, y, w, h, fill, border }, side, [from, to]) => {
  if (border[side] > 0) return true
  const upright = side === LEFT || side === RIGHT, at = side === LEFT ? x : side === RIGHT ? x + w : side === TOP ? y : y + h
  // The side can run through a row of points, which then has some of both colours. Those next to it have one each.
  const before = Math.floor(at * scale) - 1, behind = Math.ceil(at * scale)
  // Where the picture ends, so does the screen, and nobody sees a side.
  if (fill === null || before < 0 || behind >= (upright ? bare.width : bare.height)) return false
  const colour = (across: number, along: number) => colourAt(bare, upright ? [across, along] : [along, across])
  const first = Math.max(0, Math.floor(from * scale)), last = Math.min(upright ? bare.height : bare.width, Math.ceil(to * scale))
  let changes = 0
  for (let i = first; i < last; i++) if (distance(colour(before, i), colour(behind, i)) >= ALMOST) changes++
  return changes > Math.max(0, last - first) / 2
}
