// What every drawing is measured for, whatever its style: whether its words
// can be read, fit, and keep clear of each other, and whether what is pressed
// or looked at can be found. Taste is not among them. The bounds stand in
// data/eyes.json.
import data from '../../data/eyes.json' with { type: 'json' }
import { type Share, toNumber } from '../share.ts'
import type { Frame } from './look.ts'
import type { Lettered } from './ink.ts'
import type { Facts, Meeting } from './page.ts'
import type { Figured } from './figures.ts'

interface Limit { readonly kind: string; readonly text: string; readonly low?: Share; readonly high?: Share }
export type Check = keyof typeof data.checks
/** What every drawing promises from the start, in the order in which it is told. */
export const CHECKS = Object.entries(data.checks).map(([check, limit]) => ({ check, ...limit })) as unknown as readonly (Limit & { readonly check: Check })[]
const LIMITS = new Map(CHECKS.map(limit => [limit.check, limit] as const))
export const limitLow = (check: Check): number => toNumber(LIMITS.get(check)!.low!)

/** What was found at one place, or at all places where there is nothing to tell. */
export interface Measured {
  readonly check: Check
  readonly value: Share
  /** For the author, should it lie outside the bound of the check. */
  readonly say: string
  /** What makes it the same thing at another size of screen: its place, or the colours of its words. */
  readonly like?: string
  /** Why the author wants it so. */
  readonly meant?: string
}

/** Lines that a check could not measure, with how many and why, kept apart from `Measured`. */
export interface Unmeasured {
  readonly check: Check
  readonly lines: number
  readonly why: string
}

export interface Measurement {
  readonly measured: readonly Measured[]
  readonly unmeasured: readonly Unmeasured[]
}

export interface Sight {
  readonly facts: Facts
  readonly lines: readonly Lettered[]
  readonly meetings: readonly Meeting[]
  readonly figures: readonly Figured[]
  readonly frame: Pick<Frame, 'height' | 'fixed'>
}

/** Takes down what was measured, with what its author says about the place. */
export interface Notes {
  /** What is alike at another size of screen is told once. Without a word for it, that is what has the same place. */
  (check: Check, value: Share, say: string, place: string | undefined, like?: string): void
  meantAt(check: Check, place: string): string | undefined
  /** Records lines that a check could not measure and why, apart from measured readings. */
  missed(check: Check, lines: number, why: string): void
}

/** How fine ratios, shares and lengths are handed on. A browser lays out in 64ths of a pixel. */
export const MILLIONTHS = 1e6, THOUSANDTHS = 1e3, HUNDREDTHS = 100
