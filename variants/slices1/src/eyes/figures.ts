// How strongly a drawing or an icon stands out from what is around it, read
// from the picture without its letters. Styles tell little: what makes a shape
// visible can be a stroke, a fill, or a picture file.
import { fromRgb, toHex } from '../colour.ts'
import type { Figure } from './page.ts'
import { patchesOf, tally } from './palette.ts'
import type { Pixels } from './png.ts'
import { ratio } from './reading.ts'

export interface Figured {
  readonly at: string
  /** The contrast of its strongest colour with its surroundings. */
  readonly strongest: number
  readonly colour: string
  readonly on: string
}

const RING = 2            // Pixels around it, at half size.
const FEWEST = 3, LEAST = 0.002   // A colour of fewer pixels is an edge or a speck.
const SMALLEST = 8        // Something smaller is a dot, whose edges are all blur.

const pick = ({ width, height, channels, data }: Pixels, x0: number, y0: number, x1: number, y1: number, into: number[]) => {
  for (let y = Math.max(0, y0); y < Math.min(height, y1); y++) for (let x = Math.max(0, x0); x < Math.min(width, x1); x++) { const i = (y * width + x) * channels; into.push(data[i]!, data[i + 1]!, data[i + 2]!) }
}

export function figured(figures: readonly Figure[], bare: Pixels, scale: number): Figured[] {
  return figures.flatMap(({ at, x, y, w, h, mute }): Figured[] => {
    if (mute || w < SMALLEST || h < SMALLEST) return []
    const left = Math.floor(x * scale), top = Math.floor(y * scale), right = Math.ceil((x + w) * scale), bottom = Math.ceil((y + h) * scale), own: number[] = [], around: number[] = []
    pick(bare, left, top, right, bottom, own)
    pick(bare, left - RING, top - RING, right + RING, top, around); pick(bare, left - RING, bottom, right + RING, bottom + RING, around)
    pick(bare, left - RING, top, left, bottom, around); pick(bare, right, top, right + RING, bottom, around)
    if (!own.length || !around.length) return []
    const of = (list: number[], least: number) => patchesOf(tally({ width: list.length / 3, height: 1, channels: 3, data: Uint8Array.from(list) }), least)
    const on = toHex(of(around, 1)[0]!.colour), pixels = own.length / 3
    const best = of(own, Math.max(LEAST, FEWEST / pixels)).map(({ colour }) => ({ colour: toHex(colour), strongest: ratio(toHex(colour), on) })).reduce((a, b) => (b.strongest > a.strongest ? b : a))
    return [{ at, on, ...best }]
  })
}
