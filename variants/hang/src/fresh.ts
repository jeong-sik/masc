// What goes wrong in a drawing that was well in another one of the same page.
import { CHECKS, type Measured } from './eyes/checks.ts'
import { verdictOf } from './verdict.ts'

const ends = new Map(CHECKS.map(({ check, low, high }) => [check, { ...(low ? { low } : {}), ...(high ? { high } : {}) }]))
/** What its author wants so is no flaw. */
const broken = (m: Measured): boolean => m.meant === undefined && verdictOf(ends.get(m.check)!, [m]).kind === 'broken'

/** The same thing at the same place, for one element that came out otherwise. */
export const inPlace = ({ check, at, like, say }: Measured): string => JSON.stringify([check, at, like ?? say])
/** The same thing wherever it is told of: of words in the same colours the longest speak for all, and those can be others now. */
export const anywhere = ({ check, like, say }: Measured): string => JSON.stringify([check, like ?? say])

/** Of several that are the same by this, the first. */
export function fresh(before: readonly Measured[], after: readonly Measured[], same: (m: Measured) => string): Measured[] {
  const known = new Set(before.filter(broken).map(same))
  return after.filter(m => {
    if (!broken(m) || known.has(same(m))) return false
    known.add(same(m))
    return true
  })
}
