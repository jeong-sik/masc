// Reads from the drawings what the promises of a foundation speak of. Whether
// they are kept is not decided here: the add-on compares these whole numbers
// with the bounds, and `verdict` does the same where there is no add-on.
import { contrast, toRgb } from './colour.ts'
import { measured } from './eyes/counts.ts'
import type { Frame, Seen } from './eyes/look.ts'
import { area } from './eyes/palette.ts'
import type { Promise_ } from './foundation.ts'
import type { Settled, Values } from './values.ts'

/** What was measured at one frame, in steps of the last digit that the promise keeps. */
export interface Reading { readonly frame: Frame; readonly steps: number }
/** A promise with its readings. There are none where the drawing has nothing to measure. */
export interface Held { readonly promise: Promise_; readonly readings: readonly Reading[] }

const PERCENT = 100

/** A value in steps of the last digit that the promise keeps. */
export const inSteps = ({ digits }: Pick<Promise_, 'digits'>, value: number): number => Math.round(value * 10 ** digits)
export const fromSteps = ({ digits }: Pick<Promise_, 'digits'>, steps: number): number => steps / 10 ** digits

const colourOf = (settled: Settled | undefined, dark: boolean) => {
  const value = (dark ? settled?.dark : undefined) ?? settled?.light
  return value?.kind === 'colour' ? value.colour : undefined
}

function read(promise: Promise_, values: Values, seen: Seen): number | null {
  const [first, second] = promise.of.map(name => colourOf(values.get(name), seen.frame.dark))
  switch (promise.measure) {
    case 'contrast': return first && second ? contrast(first, second) : null
    case 'area': return first ? area(seen.tally, toRgb(first)) * PERCENT : null
    default: return measured(seen.counts, promise.measure)
  }
}

export const hold = (promises: readonly Promise_[], values: Values, seen: readonly Seen[]): Held[] =>
  promises.map(promise => ({ promise, readings: seen.flatMap(one => { const value = read(promise, values, one); return value === null ? [] : [{ frame: one.frame, steps: inSteps(promise, value) }] }) }))
