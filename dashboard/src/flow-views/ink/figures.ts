/** Numbers are written, not typeset: a few strokes of the brush for each digit, in the order a hand makes them. */

import { amountParts } from '../kit/words'
import { randomOf } from '../kit/seeds'
import { lerp, type Ink, type Point, type Strokes } from './brush'

type Digit = readonly [strokes: readonly (readonly Point[])[], width: number]
/** In a box of height 1. */
const DIGITS: Readonly<Record<string, Digit>> = {
  0: [[[[0.4, 0.04, 1.05], [0.16, 0.2, 0.95], [0.06, 0.52, 1.1], [0.18, 0.88, 1.15], [0.4, 0.92, 0.95], [0.58, 0.62, 1.1], [0.54, 0.22, 0.9], [0.36, 0.05, 0.7], [0.27, 0.09, 0.5]]], 0.66],
  1: [[[[0.17, 0.09, 0.9], [0.2, 0.04, 1.1], [0.22, 0.3, 1], [0.2, 0.66, 0.95], [0.17, 1, 0.9]]], 0.36],
  2: [[[[0.06, 0.27, 0.75], [0.18, 0.08, 1], [0.42, 0.07, 1.05], [0.52, 0.27, 1.1], [0.36, 0.56, 0.9], [0.12, 0.82, 0.8], [0.03, 0.94, 0.95]], [[0.03, 0.93, 1], [0.24, 0.87, 0.95], [0.45, 0.95, 1.1], [0.68, 0.89, 0.8]]], 0.7],
  3: [[[[0.06, 0.17, 0.8], [0.26, 0.04, 1], [0.5, 0.13, 1.12], [0.44, 0.33, 0.95], [0.24, 0.44, 0.7], [0.45, 0.48, 1], [0.6, 0.69, 1.2], [0.44, 0.92, 1.1], [0.17, 0.97, 0.85], [0.01, 0.86, 0.6]]], 0.64],
  4: [[[[0.37, 0.02, 1.1], [0.24, 0.28, 0.95], [0.05, 0.58, 0.95]], [[0.03, 0.61, 1.05], [0.3, 0.62, 0.9], [0.7, 0.56, 1]], [[0.49, 0.33, 1.15], [0.48, 0.66, 1.05], [0.44, 1.05, 0.8]]], 0.74],
  5: [[[[0.17, 0.07, 1.05], [0.13, 0.25, 0.9], [0.08, 0.44, 0.95]], [[0.09, 0.43, 0.85], [0.32, 0.38, 0.95], [0.56, 0.52, 1.15], [0.56, 0.78, 1.2], [0.33, 0.97, 1], [0.02, 0.92, 0.6]], [[0.15, 0.09, 1.05], [0.38, 0.08, 0.9], [0.68, 0.02, 0.95]]], 0.68],
  6: [[[[0.47, 0.02, 1.05], [0.24, 0.24, 0.95], [0.08, 0.57, 1.1], [0.14, 0.87, 1.15], [0.38, 0.97, 1.05], [0.58, 0.77, 1.1], [0.46, 0.54, 0.9], [0.22, 0.58, 0.7], [0.11, 0.72, 0.5]]], 0.64],
  7: [[[[0.05, 0.21, 0.8], [0.08, 0.1, 1.1], [0.32, 0.11, 0.9], [0.61, 0.06, 1.15], [0.5, 0.34, 1], [0.34, 0.66, 1], [0.26, 1.02, 0.85]]], 0.64],
  8: [[[[0.51, 0.18, 0.85], [0.32, 0.04, 1], [0.12, 0.19, 1], [0.27, 0.42, 0.9], [0.53, 0.68, 1.2], [0.36, 0.97, 1.1], [0.08, 0.8, 1.05], [0.24, 0.53, 0.8], [0.5, 0.27, 0.75], [0.49, 0.11, 0.55]]], 0.64],
  9: [[[[0.53, 0.2, 0.85], [0.33, 0.05, 1], [0.1, 0.24, 1.1], [0.22, 0.49, 0.95], [0.45, 0.4, 0.85], [0.55, 0.14, 0.75], [0.54, 0.48, 1.15], [0.47, 0.76, 1.15], [0.36, 1.05, 0.95]]], 0.64],
  ',': [[[[0.1, 0.9, 1], [0.11, 1, 0.9], [0.02, 1.16, 0.5]]], 0.26],
  '+': [[[[0.05, 0.53, 1.1], [0.51, 0.5, 0.9]], [[0.28, 0.26, 1], [0.27, 0.76, 0.9]]], 0.56],
  '/': [[[[0.42, 0.02, 1], [0.22, 0.55, 0.85], [0.02, 1.08, 0.8]]], 0.46],
  '?': [[[[0.08, 0.24, 0.8], [0.24, 0.05, 1.05], [0.5, 0.16, 1.1], [0.42, 0.42, 0.95], [0.27, 0.56, 0.9], [0.27, 0.72, 0.8]], [[0.26, 0.95, 1.2], [0.29, 0.99, 1.1]]], 0.6],
}
/** What ends in a long turn cannot be read with a dry end: a 9 would be a 0, an 8 an S. */
const TURNING = new Set(['8', '9'])
const GAP = 0.05

export const numberWidth = (text: string, h: number): number => ([...text].reduce((sum, c) => sum + (DIGITS[c]?.[1] ?? 0) + GAP, -GAP)) * h

// Reserve the actual widest digit for each position so a live counter can change in place.
const widest = Math.max(...Array.from({ length: 10 }, (_, digit) => DIGITS[digit]?.[1] ?? 0))

export function countAtUnitHeight(n: number): { readonly text: string; readonly width: number } {
  const parts = amountParts(n)
  const width = parts.reduce((sum, { type, value }) => sum + (type === 'integer'
    ? value.length * (widest + GAP) : numberWidth(value, 1) + GAP), -GAP)
  return { text: parts.map(part => part.value).join(''), width }
}

/** `y` is the top of the digits, and `weight` half the width of the brush for their height. */
export function writeNumber(into: Strokes, text: string, x: number, y: number, h: number, weight = 0.078, ink: Partial<Ink> = {}): void {
  const r = randomOf(`${text} ${Math.round(h)}`), all = [...text], total = all.reduce((sum, c) => sum + (DIGITS[c]?.[0].length ?? 0), 0)
  let written = 0
  for (const c of all) {
    const digit = DIGITS[c]
    if (digit === undefined) continue
    const lift = (r() - 0.5) * 0.05 * h * (h < 20 ? 0.3 : 1), [strokes, width] = digit
    for (const [j, points] of strokes.entries()) {
      const from = written++ / total, long = points.length > 5, last = j === strokes.length - 1
      into.add(points.map(([px, py, press = 1]) => [x + (px + (r() - 0.5) * 0.012) * h, y + py * h + lift + (r() - 0.5) * 0.012 * h, press * (0.94 + r() * 0.12)]), {
        w: weight * h, dens: 4.4, wet: 0.55, dry: [0, TURNING.has(c) ? 0.4 : long ? 0.56 : last ? 0.5 : 0.3], tail: 0.55, rim: 0.22, grain: 0.3, halo: 0.55, bristle: 0.5, seed: r() * 90, ...ink, ...(TURNING.has(c) && ink.dry !== undefined ? { dry: [ink.dry[0], Math.min(0.36, ink.dry[1])] as const } : {}), t: [from * 0.9, (from + 0.9 / total) * 0.9],
      })
    }
    x += (width + GAP) * h
  }
}

/** 正, the way things are counted by hand: one stroke for one piece. */
const TALLY: readonly (readonly Point[])[] = [
  [[0.1, 0.13, 1], [0.45, 0.15, 0.8], [0.9, 0.1, 0.9]], [[0.51, 0.13, 1], [0.52, 0.5, 0.85], [0.5, 0.9, 0.9]], [[0.54, 0.5, 1], [0.7, 0.5, 0.8], [0.89, 0.47, 0.9]],
  [[0.23, 0.46, 1.05], [0.24, 0.66, 0.85], [0.23, 0.9, 0.9]], [[0.02, 0.92, 1], [0.45, 0.93, 0.85], [1, 0.87, 1]],
]
const TALLY_STEP = 1.26
export const tallyWidth = (n: number, size: number): number => Math.ceil(n / 5) * size * TALLY_STEP - size * (TALLY_STEP - 1)

/** The last `late` strokes have the other ink. */
export function writeTally(into: Strokes, n: number, x: number, y: number, size: number, late: number, ink: Partial<Ink>, lateInk: Partial<Ink>): void {
  const r = randomOf(`tally ${Math.round(size)}`)
  for (let i = 0; i < n; i++) {
    const cx = x + Math.floor(i / 5) * size * TALLY_STEP, jx = (r() - 0.5) * 0.05, jy = (r() - 0.5) * 0.05, points = TALLY[i % 5] ?? []
    into.add(points.map(([px, py, press = 1]) => [cx + (px + jx) * size, y + (py + jy) * size, press * (0.9 + r() * 0.2)]), {
      w: size * 0.07, dens: 3.8, wet: 0.4, dry: [0, 0.42 + r() * 0.16], tail: 0.5, rim: 0.2, grain: 0.35, halo: 0.3, seed: r() * 90, ...(i >= n - late ? lateInk : ink), t: [lerp(0, 0.9, i / n), lerp(0, 0.9, (i + 0.9) / n)],
    })
  }
}
