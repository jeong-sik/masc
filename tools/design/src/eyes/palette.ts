// The colours that a drawing is made of, by the area each one covers. The
// pixels are read once, into bins; everything else is asked of the bins.
import { type Colour, fromRgb, type Rgb, toHex, toOklab } from '../colour.ts'
import type { Share } from '../share.ts'
import type { Pixels } from './png.ts'

type Lab = readonly [number, number, number]
interface Bin { readonly count: number; readonly rgb: Rgb; readonly lab: Lab }
export interface Tally { readonly total: number; readonly bins: readonly Bin[] }
export interface Patch { readonly colour: Colour; readonly hex: string; readonly share: number }

const SHIFT = 3                       // Colours within 8 steps of 256 in every channel share a bin.
const SIDE = 256 >> SHIFT
export const BINS = SIDE ** 3
export const binOf = (r: number, g: number, b: number): number => ((r >> SHIFT) * SIDE + (g >> SHIFT)) * SIDE + (b >> SHIFT)
const NEAR = 0.035                    // In OKLab, two patches that look like one colour.
const SMALLEST = 0.001                // A tenth of a percent of the picture.

const apart = (a: Lab, b: Lab) => Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2])

export function tally({ width, height, channels, data }: Pixels): Tally {
  const count = new Uint32Array(BINS), sum = new Float64Array(BINS * 3), end = width * height * channels
  for (let at = 0; at < end; at += channels) {
    const r = data[at]!, g = data[at + 1]!, b = data[at + 2]!, bin = binOf(r, g, b)
    count[bin]!++
    sum[bin * 3]! += r; sum[bin * 3 + 1]! += g; sum[bin * 3 + 2]! += b
  }
  const bins: Bin[] = []
  count.forEach((n, bin) => {
    if (!n) return
    const rgb: Rgb = [sum[bin * 3]! / n / 255, sum[bin * 3 + 1]! / n / 255, sum[bin * 3 + 2]! / n / 255]
    bins.push({ count: n, rgb, lab: toOklab(rgb) })
  })
  return { total: width * height, bins: bins.sort((a, b) => b.count - a.count) }
}

/** Colours that look alike counted as one, the widest first. Text edges make noise, not patches. */
export const patches = (tally: Tally): Patch[] => patchesOf(tally, SMALLEST)

/** The same, of those that cover at least this share. There is always one. */
export function patchesOf({ total, bins }: Tally, smallest: number): Patch[] {
  const found: { rgb: Rgb; lab: Lab; count: number }[] = []
  for (const { rgb, lab, count } of bins) {
    if (count / total < smallest / 4 && found.length) break
    const same = found.find(f => apart(f.lab, lab) < NEAR)
    if (same) same.count += count
    else found.push({ rgb, lab, count })
  }
  return found.sort((a, b) => b.count - a.count).filter((f, i) => i === 0 || f.count / total >= smallest)
    .map(({ rgb, count }) => { const colour = fromRgb(rgb); return { colour, hex: toHex(colour), share: count / total } })
}

/** The pixels that look like this colour, of all. */
export function area({ total, bins }: Tally, wanted: Rgb): Share {
  const lab = toOklab(wanted)
  return [bins.reduce((n, bin) => (apart(bin.lab, lab) < NEAR ? n + bin.count : n), 0), total]
}
