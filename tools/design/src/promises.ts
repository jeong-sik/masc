// Reads from the drawings what the promises of a foundation speak of. Whether
// they are kept is not decided here: the add-on compares these numbers with
// the bounds, and `verdict` does the same where there is no add-on.
import { contrast, toRgb } from './colour.ts'
import { measured } from './eyes/counts.ts'
import type { Seen } from './eyes/look.ts'
import { area } from './eyes/palette.ts'
import { type Measure, type Promise_, sortOf } from './foundation.ts'
import { nameOf } from './frames.ts'
import type { Bound, Reading } from './protocol.ts'
import { inParts, type Share, toNumber, written } from './share.ts'
import type { Settled, Values } from './values.ts'

/** How fine each measure is. The others are counted. */
const FINE: Partial<Record<Measure, number>> = { contrast: 1e6, smallest: 100, lead: 100, radius: 100, screens: 100 }
const PERCENT = 100

const colourOf = (settled: Settled | undefined, dark: boolean) => {
  const value = (dark ? settled?.dark : undefined) ?? settled?.light
  return value?.kind === 'colour' ? value.colour : undefined
}

function read({ measure, of }: Promise_, values: Values, seen: Seen): Share | undefined {
  const [first, second] = of.map(name => colourOf(values.get(name), seen.frame.dark))
  if (measure === 'area') return first && area(seen.tally, toRgb(first))
  const value = measure === 'contrast' ? (first && second ? contrast(first, second) : null) : measured(seen.counts, measure)
  return value === null ? undefined : inParts(value, FINE[measure] ?? 1)
}

/** A share of the picture is written in percent. */
const bound = ({ measure }: Promise_, value: number): Share => { const [parts, whole] = written(value); return [parts, measure === 'area' ? whole * PERCENT : whole] }

const past = (value: number, low: number, high: number) => Math.max(low - value, value - high)
/** Two digits, cut so that a number outside its bound never reads as the bound. */
const told = (value: number, low: number, high: number) => String((value < low ? Math.floor(value * 100) : value > high ? Math.ceil(value * 100) : Math.round(value * 100)) / 100)

export const hold = (promises: readonly Promise_[], values: Values, seen: readonly Seen[]): Bound[] => promises.map(promise => {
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
