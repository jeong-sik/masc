/** From a number to its size: one rule for the light and one for the wax, each the same everywhere in the picture. */

/** The next of the round numbers 5, 7.5, 10, 15, 20, 30 … A scale that ends there stands still while its numbers move a little. */
function roundUp(n: number): number {
  let low = 5
  while (low < n) {
    if (low * 1.5 >= n) return low * 1.5
    low *= 2
  }
  return low
}

/** The shortest wax that still has a drop. */
const DROP = 13
/** A backlog from here on is a full bar where there is nothing larger. */
const FULL = 36
/** So much fills the room of a small row. More is longer, and takes some of the name's. */
const FULL_SMALL = 15

export interface WaxRule {
  /** Width of the wax for this much waiting work. */
  readonly length: (backlog: number) => number
  /** The longest there can be. The colour runs along it, so that the same length has the same red. */
  readonly full: number
}

/**
 * `most` is the largest backlog there is, `large` the room for wax in a large row, and `small` that in a small one, null
 * where there is only one kind. Only the largest number of all moves the scale, and in steps: nobody's wax grows or
 * shrinks because of what waits for a neighbour.
 */
export function waxRule(most: number, large: number, small: number | null): WaxRule {
  const top = Math.max(FULL, roundUp(most))
  // The curve that fills both rooms, if it need not bend too much for it.
  const power = small === null ? 1 : Math.min(1.5, Math.max(0.6, Math.log((large - DROP) / Math.max(1, small - DROP)) / Math.log(top / FULL_SMALL)))
  const unit = Math.min((large - DROP) / top ** power, small === null ? Infinity : (small - DROP) / FULL_SMALL ** power)
  return { length: (backlog) => DROP + Math.max(0, unit) * backlog ** power, full: large }
}

/** The light for the most deliveries is never wider than this. */
const WIDEST = 64
const LIGHT_POWER = 0.36
/** The unit follows the numbers when it is this much too small. When it is too large it follows at once. */
const MUCH_TOO_SMALL = 1.3

/** Light with nothing in it: a line that brought nothing, or nobody knows what. */
export const THREAD = 2.4

export const lightWidth = (delivered: number | null, unit: number): number => delivered === null ? THREAD : THREAD + unit * delivered ** LIGHT_POWER

/** The largest unit with which every light has room where it leaves the glass. */
export function lightUnit(lights: readonly { readonly delivered: number | null; readonly room: number }[], held: number | null): number {
  const most = lights.reduce((unit, { delivered, room }) => delivered === null || delivered === 0 ? unit
    : Math.min(unit, (Math.min(room, WIDEST) - THREAD) / delivered ** LIGHT_POWER), 14)
  return held !== null && held <= most && held * MUCH_TOO_SMALL >= most ? held : most
}
