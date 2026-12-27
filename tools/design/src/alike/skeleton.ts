// How much of two drawings has a counterpart in the other: a thing of the same
// kind at about the same place, and about as wide. One page in another dress
// or after an edit has nearly all of it, and pages of different builds little.
// An idea that was laid out in other proportions is not found by this.
import { PHONE } from '../frames.ts'
import type { Thing, Things, Words } from './things.ts'

/** How far apart two counterparts are at most, in widths of the page. Down, in screens, and in their own width they may be apart by twice as much. */
const FAR = 0.3, DOWN = 0.5, WIDE = 0.5

export interface Pair { readonly one: Thing; readonly other: Thing; readonly weight: number }

/** Each thing with one of the other drawing, the heaviest and nearest first. */
export function paired(one: Things, other: Things): readonly Pair[] {
  const all: Pair[] = []
  for (const a of one.all) for (const b of other.all) if (a.kind === b.kind) {
    const apart = Math.abs(a.seen.x - b.seen.x) + DOWN * Math.abs(a.seen.y - b.seen.y) + WIDE * Math.abs(a.seen.w - b.seen.w)
    if (apart < FAR) all.push({ one: a, other: b, weight: (1 - apart / FAR) * Math.min(a.weight, b.weight) })
  }
  const taken = new Set<Thing>()
  return all.sort((a, b) => b.weight - a.weight).filter(({ one: a, other: b }) => {
    if (taken.has(a) || taken.has(b)) return false
    taken.add(a).add(b)
    return true
  })
}

/** From 0 to 1, which is the same drawing. Both have something in them. */
export const inBoth = (one: Things, other: Things, pairs: readonly Pair[]): number => (2 * pairs.reduce((sum, p) => sum + p.weight, 0)) / (one.weight + other.weight)

/** The largest words of two drawings, and how far they are apart, in widths and in screens. */
export interface Titles { readonly one: Words; readonly other: Words; readonly across: number; readonly down: number }

const TITLE = { across: 0.05, down: 0.15, larger: 1.5 }
/** Only where they are at about the same place, and about as large. */
export function titlesOf({ title: one, width, screen }: Things, { title: other }: Things): Titles | undefined {
  if (!one || !other) return undefined
  const sizes = [one.letters.size, other.letters.size], middle = one.letters.centred && other.letters.centred
  const across = Math.abs(one.at.x - other.at.x + (middle ? (one.at.w - other.at.w) / 2 : 0)) / width, down = Math.abs(one.at.y - other.at.y) / screen
  return across <= TITLE.across && down <= TITLE.down && Math.max(...sizes) <= TITLE.larger * Math.min(...sizes) ? { one, other, across, down } : undefined
}

/**
 * From how much on in both, one drawing stands on the skeleton of the other:
 * with the largest words of both at one place, and without. A wide page has
 * more room to put a thing elsewhere, so there the same number says more. Of
 * 11,217 pairs of wide pages about different things none came to so much, and
 * of 30 pairs of one page in two dresses all did.
 */
export const boundAt = ({ width }: Things, titled: boolean): number => (width < PHONE ? (titled ? 0.45 : 0.6) : titled ? 0.4 : 0.55)
