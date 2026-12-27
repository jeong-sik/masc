// Parts of a whole, as two whole numbers: 5% is [5, 100]. What can be counted
// is handed over as it was counted, so nobody who compares it with a bound has
// to round.
export type Share = readonly [parts: number, whole: number]

const LIMIT = 2 ** 31
/** Whether the add-on can compare it: it multiplies the parts of one with the whole of another, and its numbers end at 2^62. */
export const fits = ([parts, whole]: Share): boolean => parts < LIMIT && whole < LIMIT

// 1.15 * 100 comes out a hair below 115.
const NOISE = 4 * Number.EPSILON
/** A number that was measured, as fine as it was measured. What is finer is dropped: 4.4999997 does not become 4.5. */
export const inParts = (value: number, whole: number): Share => [Math.floor(value * whole * (1 + NOISE)), whole]

/**
 * The same beside the bounds that an author wrote, in as many parts as it takes to stay on its side of both: 4.4999997 does
 * not become 4.5, 12.0004 does not become 12, and "= 12.0004" is kept by it.
 */
export function onItsSide(value: number, whole: number, low: number, high: number): Share {
  const sideOf = (n: number) => (n < low * (1 - NOISE) ? -1 : n > high * (1 + NOISE) ? 1 : 0), side = sideOf(value)
  for (let parts = whole; parts < LIMIT; parts *= 10) {
    const found = [Math.round, Math.floor, Math.ceil].map(round => round(value * parts)).find(n => n < LIMIT && sideOf(n / parts) === side)
    if (found !== undefined) return [found, parts]
  }
  return inParts(value, whole)
}

/** A number as somebody wrote it down, in decimals. One with more of them than can be compared does not fit. */
export function written(value: number): Share {
  let whole = 1
  while (whole < LIMIT && Math.round(value * whole) / whole !== value) whole *= 10
  return [Math.round(value * whole), whole]
}

export const atMost = ([a, ofA]: Share, [b, ofB]: Share): boolean =>
  ofA > 0 && ofB > 0 && BigInt(a) * BigInt(ofB) <= BigInt(b) * BigInt(ofA)
export const toNumber = ([parts, whole]: Share): number => parts / whole
