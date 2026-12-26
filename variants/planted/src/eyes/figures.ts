// How strongly a drawing or an icon stands out from what is around it or from
// its own ground, read from the picture without its letters. Styles tell
// little: what makes a shape visible can be a stroke, a fill, or a picture file.
import { fromRgb, toHex } from '../colour.ts'
import type { Area, Figure } from './page.ts'
import { patchesOf, tally } from './palette.ts'
import type { Pixels } from './png.ts'
import { ratio } from './reading.ts'

export interface Figured {
  readonly at: string
  /** The contrast of its strongest colour with its surroundings, or with its own ground where that is more. */
  readonly strongest: number
  readonly colour: string
  readonly on: string
}

/** Blur takes from a thin line much of its contrast. What stands out by less is looked at again from close by. */
export const FAINT = 4.5
const RING = 2            // Pixels around it.
const FEWEST = 3, LEAST = 0.002   // A colour of fewer pixels is an edge or a speck.
const SMALLEST = 8        // Something smaller is a dot, whose edges are all blur.

const pick = ({ width, height, channels, data }: Pixels, x0: number, y0: number, x1: number, y1: number, into: number[]) => {
  for (let y = Math.max(0, y0); y < Math.min(height, y1); y++) for (let x = Math.max(0, x0); x < Math.min(width, x1); x++) { const i = (y * width + x) * channels; into.push(data[i]!, data[i + 1]!, data[i + 2]!) }
}

const sidesOf = ({ x, y, w, h }: Area, scale: number) => [Math.floor(x * scale), Math.floor(y * scale), Math.ceil((x + w) * scale), Math.ceil((y + h) * scale)] as const
const coloursOf = (list: number[], least: number) => patchesOf(tally({ width: list.length / 3, height: 1, channels: 3, data: Uint8Array.from(list) }), least).map(p => toHex(p.colour))

/** The widest colour around an area, as far as the picture shows any. */
export function groundAround(area: Area, bare: Pixels, scale: number): string | undefined {
  const [left, top, right, bottom] = sidesOf(area, scale), ring: number[] = []
  pick(bare, left - RING, top - RING, right + RING, top, ring); pick(bare, left - RING, bottom, right + RING, bottom + RING, ring)
  pick(bare, left - RING, top, left, bottom, ring); pick(bare, right, top, right + RING, bottom, ring)
  return ring.length ? coloursOf(ring, 1)[0] : undefined
}

export function figured(figure: Figure, bare: Pixels, scale: number): Figured | undefined {
  if (figure.mute || figure.w < SMALLEST || figure.h < SMALLEST) return undefined
  const own: number[] = [], ground = groundAround(figure, bare, scale)
  pick(bare, ...sidesOf(figure, scale), own)
  if (!own.length || !ground) return undefined
  const colours = coloursOf(own, Math.max(LEAST, (FEWEST * 3) / own.length))
  // The widest of its own colours is the ground of a picture that fills its box.
  const pairs = [ground, colours[0]!].flatMap(on => colours.map(colour => ({ on, colour, strongest: ratio(colour, on) })))
  return { at: figure.at, ...pairs.reduce((a, b) => (b.strongest > a.strongest ? b : a)) }
}
