// Holds the promises of a foundation against what was drawn.
import { contrast, toRgb } from './colour.ts'
import { measured } from './eyes/counts.ts'
import type { Frame, Seen } from './eyes/look.ts'
import { area } from './eyes/palette.ts'
import type { Promise_, Settled, Values } from './foundation.ts'

export interface Held {
  readonly promise: Promise_
  readonly kept: boolean
  /** What was measured, in the unit of the promise; null when the drawing has nothing to measure. */
  readonly measured: number | null
  /** The frame it was measured in, for what differs between frames. */
  readonly frame: Frame | undefined
}

const PERCENT = 100
// Rounding of layout and of colour must not break a promise.
const SLACK = 0.005

const colourOf = (settled: Settled | undefined, dark: boolean) => {
  const value = (dark ? settled?.dark : undefined) ?? settled?.light
  return value?.kind === 'colour' ? value.colour : undefined
}

export const within = ({ low, high }: Pick<Promise_, 'low' | 'high'>, value: number): boolean =>
  value >= low - Math.abs(low === -Infinity ? 0 : low) * SLACK && value <= high + Math.abs(high === Infinity ? 0 : high) * SLACK

function read(promise: Promise_, values: Values, seen: Seen): number | null {
  const [first, second] = promise.of.map(name => colourOf(values.get(name), seen.frame.dark))
  switch (promise.measure) {
    case 'contrast': return first && second ? contrast(first, second) : null
    case 'area': {
      const share = first ? area(seen.tally, toRgb(first)) : null
      return share === null ? null : promise.unit === '%' ? share * PERCENT : share
    }
    default: return measured(seen.counts, promise.measure)
  }
}

/** How far past its bound a value lies; what is kept lies at zero. */
const past = ({ low, high }: Promise_, value: number) => Math.max(0, low === -Infinity ? 0 : low - value, high === Infinity ? 0 : value - high)

/** Each promise once, in the frame that keeps it worst. */
export function hold(promises: readonly Promise_[], values: Values, seen: readonly Seen[]): Held[] {
  return promises.map(promise => {
    let worst: Held = { promise, kept: true, measured: null, frame: undefined }
    for (const one of seen) {
      const value = read(promise, values, one)
      if (value === null) continue
      if (worst.measured === null || past(promise, value) > past(promise, worst.measured)) {
        worst = { promise, kept: within(promise, value), measured: value, frame: one.frame }
      }
    }
    return worst
  })
}
