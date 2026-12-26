// Reads from the drawings what the promises of a foundation speak of. Whether
// they are kept is not decided here: the add-on compares these numbers with
// the bounds, and `verdict` does the same where there is no add-on.
import { contrast, toRgb } from './colour.ts'
import { measured } from './eyes/counts.ts'
import type { Seen } from './eyes/look.ts'
import { area } from './eyes/palette.ts'
import { type Measure, type Keep, sortOf } from './foundation.ts'
import { nameOf } from './frames.ts'
import type { Bound, Reading } from './protocol.ts'
import { atMost, fits, inParts, type Share, toNumber, written } from './share.ts'
import type { Settled, Values } from './values.ts'

/** How fine each measure is. The others are counted. */
const FINE: Partial<Record<Measure, number>> = { contrast: 1e6, smallest: 100, lead: 100, radius: 100, screens: 100 }
const PERCENT = 100

const colourOf = (settled: Settled | undefined, dark: boolean) => {
  const value = (dark ? settled?.dark : undefined) ?? settled?.light
  return value?.kind === 'colour' ? value.colour : undefined
}

function read(promise: Keep, values: Values, seen: Seen): Share | undefined {
  const { measure, of, low, high } = promise
  const [first, second] = of.map(name => colourOf(values.get(name), seen.frame.dark))
  if (measure === 'area') return first && area(seen.tally, toRgb(first))
  const value = measure === 'contrast' ? (first && second ? contrast(first, second) : null) : measured(seen.counts, measure)
  if (value === null || !Number.isFinite(value)) return undefined

  const exact = written(value)
  if (fits(exact)) return exact

  // The wire bounds the size of both integers. A coarser reading must
  // agree with the measured value on both sides of the promise.
  const whole = FINE[measure] ?? 1
  const below = inParts(value, whole)
  const above: Share = [Math.ceil(value * whole), whole]
  const lower = Number.isFinite(low) ? bound(promise, low) : undefined
  const upper = Number.isFinite(high) ? bound(promise, high) : undefined
  return [below, above].find(part => fits(part)
    && (!lower || atMost(lower, part) === (low <= value))
    && (!upper || atMost(part, upper) === (value <= high)))
}

/** A share of the picture is written in percent. */
const bound = ({ measure }: Keep, value: number): Share => { const [parts, whole] = written(value); return [parts, measure === 'area' ? whole * PERCENT : whole] }

const past = (value: number, low: number, high: number) => Math.max(low - value, value - high)
/** Two digits, cut so that a number outside its bound never reads as the bound. */
const told = (value: number, low: number, high: number) => String((value < low ? Math.floor(value * 100) : value > high ? Math.ceil(value * 100) : Math.round(value * 100)) / 100)

export const hold = (promises: readonly Keep[], values: Values, seen: readonly Seen[]): Bound[] => promises.map(promise => {
  const { low, high, unit, text } = promise, scale = promise.measure === 'area' ? PERCENT : 1
  const readings = seen.flatMap(one => {
    const value = read(promise, values, one), number = value && toNumber(value) * scale
    return value && number !== undefined ? [{ number, reading: { value, say: `${told(number, low, high)}${unit} at ${nameOf(one.frame)}` } satisfies Reading }] : []
  })
  return {
    text, sort: sortOf(promise), ...(Number.isFinite(low) ? { low: bound(promise, low) } : {}), ...(Number.isFinite(high) ? { high: bound(promise, high) } : {}),
    readings: readings.sort((a, b) => past(b.number, low, high) - past(a.number, low, high)).map(r => r.reading),
  }
})
