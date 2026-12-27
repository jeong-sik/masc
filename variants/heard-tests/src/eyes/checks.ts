// What every drawing is measured for, whatever its style: whether its words
// can be read, fit, and keep clear of each other, and whether what is pressed
// or looked at can be found. Taste is not among them. The bounds stand in
// data/eyes.json.
import data from '../../data/eyes.json' with { type: 'json' }
import type { A11yCheck } from '../a11y.ts'
import type { Built } from '../built.ts'
import type { Share } from '../share.ts'
import type { ShowsSide } from './box-sides.ts'
import type { Frame } from './look.ts'
import type { Heard, Stop } from './hear.ts'
import type { Lettered, Read } from './ink.ts'
import type { Facts, Meeting, Writing } from './page.ts'
import type { Figured } from './figures.ts'
import type { Placed } from './nodes.ts'
import type { Struck } from './struck.ts'

interface Limit { readonly kind: string; readonly text: string; readonly low?: Share; readonly high?: Share }
export type Check = keyof typeof data.checks
/** What every drawing promises from the start, in the order in which it is told. */
export const CHECKS = Object.entries(data.checks).map(([check, limit]) => ({ check, ...limit })) as unknown as readonly (Limit & { readonly check: Check })[]

/** Where a check draws the line, as a number to tell its author. */
export function boundOf(check: Check): number {
  const limit = data.checks[check], [parts = 0, whole = 1] = 'low' in limit ? limit.low : limit.high
  return parts / whole
}

/** Beyond this share something lies over the words of a line. What can be seen in their place belongs to that, not to them. */
export const HIDDEN = boundOf('covered')

/** What was found at one place, or at all places where there is nothing to tell. */
export interface Measured {
  readonly check: Check
  readonly value: Share
  /** For the author, should it lie outside the bound of the check. */
  readonly say: string
  /** The place that this names. */
  readonly at?: string
  /** What makes it the same thing at another size of screen: its place, or the colours of its words. */
  readonly like?: string
  /** Why the author wants it so. */
  readonly meant?: string
  /** Separate APCA-W3 perceptual contrast metric recorded alongside WCAG 2.2 contrast. */
  readonly apca?: A11yCheck
}

export interface Sight {
  readonly facts: Facts
  readonly lines: readonly Lettered[]
  /** What stands in the fields of a form. */
  readonly typed: readonly (Writing & Read)[]
  readonly meetings: readonly Meeting[]
  readonly figures: readonly Figured[]
  /** Lines that run through words and on past them. */
  readonly struck: readonly Struck[]
  readonly showsSide: ShowsSide
  /** Where each element lies that has a mark, in the order in which they are written. */
  readonly nodes: readonly Placed[]
  /** What is read out of it, in that order, and where the keyboard stops. */
  readonly heard: readonly Heard[]
  readonly stops: readonly Stop[]
  /** How it is built from parts, where that is known. */
  readonly built: Built | undefined
  /** The picture has one colour, and no words stand on it. */
  readonly blank: boolean
  readonly frame: Pick<Frame, 'height' | 'fixed'>
}

/** Takes down what was measured, with what its author says about the place. */
export interface Notes {
  /** What is alike at another size of screen is told once. Without a word for it, that is what has the same place. */
  (check: Check, value: Share, say: string, place: string | undefined, like?: string, apca?: A11yCheck): void
  meantAt(check: Check, place: string): string | undefined
}

/** How fine ratios, shares and lengths are handed on. A browser lays out in 64ths of a pixel. */
export const MILLIONTHS = 1e6, THOUSANDTHS = 1e3, HUNDREDTHS = 100
