// The colours that a drawing is made of, by the area each one covers. The
// pixels are read once, into bins; everything else is asked of the bins.
import { type Colour, fromRgb, type Rgb, toHex, toOklab } from '../colour.ts'
import type { Pixels } from './png.ts'

type Lab = readonly [number, number, number]
interface Bin { readonly count: number; readonly rgb: Rgb; readonly lab: Lab }
export interface Tally { readonly total: number; readonly bins: readonly Bin[] }
export interface Patch { readonly colour: Colour; readonly hex: string; readonly share: number }

const SHIFT = 3                       // Colours within 8 steps of 256 in every channel share a bin.
const SIDE = 256 >> SHIFT
const NEAR = 0.035                    // In OKLab, two patches that look like one colour.
const SMALLEST = 0.001                // A tenth of a percent of the picture.

const apart = (a: Lab, b: Lab) => Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2])

export function tally({ width, height, channels, data }: Pixels): Tally {
  const count = new Uint32Array(SIDE ** 3), sum = new Float64Array(SIDE ** 3 * 3), end = width * height * channels
  for (let at = 0; at < end; at += channels) {
    const r = data[at]!, g = data[at + 1]!, b = data[at + 2]!
    const bin = ((r >> SHIFT) * SIDE + (g >> SHIFT)) * SIDE + (b >> SHIFT)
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
export function patches({ total, bins }: Tally): Patch[] {
  const found: { rgb: Rgb; lab: Lab; count: number }[] = []
  for (const { rgb, lab, count } of bins) {
    if (count / total < SMALLEST / 4) break
    const same = found.find(f => apart(f.lab, lab) < NEAR)
    if (same) same.count += count
    else found.push({ rgb, lab, count })
  }
  return found.filter(f => f.count / total >= SMALLEST).sort((a, b) => b.count - a.count)
    .map(({ rgb, count }) => { const colour = fromRgb(rgb); return { colour, hex: toHex(colour), share: count / total } })
}

/** The share of the picture that looks like this colour. */
export function area({ total, bins }: Tally, wanted: Rgb): number {
  const lab = toOklab(wanted)
  return bins.reduce((n, bin) => (apart(bin.lab, lab) < NEAR ? n + bin.count : n), 0) / total
}

const PART = 0.15, INK = 0.12, RIM = 0.14

/**
 * What lies behind words over a picture or a gradient: of the colours that
 * fill at least a part of the rim of their line, the one the ink is hardest to
 * see on. Letters are kept out, since their soft edges are of neither colour.
 */
export function behind({ width, height, channels, data }: Pixels, scale: number, box: { x: number; y: number; w: number; h: number }, ink: Rgb, seen: (rgb: Rgb) => number): Rgb | undefined {
  const x0 = Math.max(0, Math.floor(box.x * scale) - 2), x1 = Math.min(width, Math.ceil((box.x + box.w) * scale) + 2)
  const y0 = Math.max(0, Math.floor(box.y * scale)), y1 = Math.min(height, Math.ceil((box.y + box.h) * scale)), rim = Math.max(1, Math.round((y1 - y0) * RIM))
  if (x1 - x0 < 1 || y1 - y0 < 1) return undefined
  const kept: number[] = []
  for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) {
    if (y >= y0 + rim && y < y1 - rim && x >= x0 + 2 && x < x1 - 2) continue
    const at = (y * width + x) * channels
    kept.push(data[at]!, data[at + 1]!, data[at + 2]!)
  }
  const inkLab = toOklab(ink), { bins } = tally({ width: kept.length / 3, height: 1, channels: 3, data: Uint8Array.from(kept) })
  const rest = bins.filter(b => apart(b.lab, inkLab) > INK), total = rest.reduce((n, b) => n + b.count, 0)
  const found: { rgb: Rgb; lab: Lab; count: number }[] = []
  for (const { rgb, lab, count } of rest) {
    const same = found.find(f => apart(f.lab, lab) < NEAR * 2)
    if (same) same.count += count
    else found.push({ rgb, lab, count })
  }
  return found.filter(f => f.count / total >= PART).sort((a, b) => seen(a.rgb) - seen(b.rgb))[0]?.rgb
}
