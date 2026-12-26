// What somebody notices between two pictures of the same place.
import { luminance } from '../colour.ts'
import type { Pixels } from './png.ts'

export interface Noticed {
  /** So many of its points came out otherwise. */
  readonly points: number
  /**
   * The contrast of such a point with itself in the other picture, by WCAG's
   * measure. So many have it or more as a line of the length that was asked for
   * has points, or a third of all where that is less: the rest can be soft edges.
   */
  readonly contrast: number
}

/** The sum of all three channels. Less comes of painting the same thing twice. */
const SEEN = 18
/** Fewer points are the edge of a letter that was painted anew. */
const FEWEST = 4

export function noticed(before: Pixels, after: Pixels, line: number): Noticed {
  const found: number[] = [], light = ({ data }: Pixels, at: number) => luminance([data[at]! / 255, data[at + 1]! / 255, data[at + 2]! / 255]) + 0.05
  for (let i = 0; i < before.width * before.height; i++) {
    const a = i * before.channels, b = i * after.channels
    const far = Math.abs(before.data[a]! - after.data[b]!) + Math.abs(before.data[a + 1]! - after.data[b + 1]!) + Math.abs(before.data[a + 2]! - after.data[b + 2]!)
    if (far <= SEEN) continue
    const was = light(before, a), is = light(after, b)
    found.push(Math.max(was, is) / Math.min(was, is))
  }
  if (found.length < FEWEST) return { points: 0, contrast: 1 }
  const enough = Math.max(1, Math.round(Math.min(line, found.length / 3)))
  return { points: found.length, contrast: Float64Array.from(found).sort().at(-enough)! }
}
