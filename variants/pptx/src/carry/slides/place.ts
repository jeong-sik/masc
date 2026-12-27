// Where things lie on a slide, and how large they are there. Its lengths are
// EMU, of which an inch has 914,400, and its letters and lines are in 1/100 pt.
import type { Region } from '../../eyes/look.ts'
import type { Matrix } from '../matrix.ts'
import { tag, type Xml } from './xml.ts'

/** EMU of a px where nothing speaks against it. 1920 px are 13.333 in then, as on the usual wide slide. */
const USUAL = 6_350
/** How long a side of a slide can be (ST_SlideSizeCoordinate, ECMA-376-1, 19.7.16). */
const LEAST = 914_400, MOST = 51_206_400
/** EMU in 1/100 pt. */
const HUNDREDTH = 127

/** EMU of a px for a sheet of this size. A small sheet is larger on its slide, and a large one smaller. */
export const unitOf = ({ width, height }: Pick<Region, 'width' | 'height'>): number => Math.min(MOST / Math.max(width, height), Math.max(USUAL, LEAST / Math.min(width, height)))
export const emu = (px: number, unit: number): number => Math.round(px * unit)
export const hundredths = (px: number, unit: number): number => Math.round((px * unit) / HUNDREDTH)

/** How much wider and taller something is seen than it lies flat. */
export const growth = ([a, b, c, d]: Matrix): readonly [across: number, down: number] => [Math.hypot(a, b), Math.hypot(c, d)]
const mirrors = ([a, b, c, d]: Matrix): boolean => a * d - b * c < 0
/** Whether letters look the same on this way, but for their size and where they lean. */
export const isEven = (way: Matrix): boolean => { const NEAR = 0.002, [across, down] = growth(way); return !mirrors(way) && Math.abs(across - down) <= NEAR * across }

/** The place of a shape. It is told as if it lay flat, and then turned around its middle, clockwise. */
export function placed(box: Region, way: Matrix, unit: number): Xml {
  const [a, b, c, d, e, f] = way, [across, down] = growth(way), middle = [box.x + box.width / 2, box.y + box.height / 2] as const, width = box.width * across, height = box.height * down
  const x = a * middle[0] + c * middle[1] + e - width / 2, y = b * middle[0] + d * middle[1] + f - height / 2
  // In 1/60,000 of a degree, from 0 to a whole turn.
  const DEGREE = 60_000, ROUND = 360 * DEGREE, turn = ((Math.round((Math.atan2(b, a) * 180 * DEGREE) / Math.PI) % ROUND) + ROUND) % ROUND
  return tag('a:xfrm', { rot: turn || undefined, flipV: mirrors(way) ? 1 : undefined }, tag('a:off', { x: emu(x, unit), y: emu(y, unit) }), tag('a:ext', { cx: emu(width, unit), cy: emu(height, unit) }))
}
