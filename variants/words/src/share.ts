// Parts of a whole, as two whole numbers: 5% is [5, 100]. What can be counted
// is handed over as it was counted, so nobody who compares it with a bound has
// to round.
export type Share = readonly [parts: number, whole: number]

/** The add-on multiplies the parts of one with the whole of another, and its numbers end at 2^62. */
const LIMIT = 2 ** 31
export const fits = ([parts, whole]: Share): boolean => parts < LIMIT && whole < LIMIT

/** A number that was measured, as fine as it was measured. */
export const inParts = (value: number, whole: number): Share => [Math.round(value * whole), whole]

/** A number as somebody wrote it down, in decimals. */
export function written(value: number): Share {
  const whole = 10 ** (String(value).split('.')[1] ?? '').length
  return [Math.round(value * whole), whole]
}

export const atMost = ([a, ofA]: Share, [b, ofB]: Share): boolean => BigInt(a) * BigInt(ofB) <= BigInt(b) * BigInt(ofA)
export const toNumber = ([parts, whole]: Share): number => parts / whole
