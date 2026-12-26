// What goes wrong in a drawing that was well in another one of the same page.
import { CHECKS, type Measured } from './eyes/checks.ts'
import { verdictOf } from './verdict.ts'

const ends = new Map(CHECKS.map(({ check, low, high }) => [check, { ...(low ? { low } : {}), ...(high ? { high } : {}) }]))
/** What its author wants so is no flaw. */
const broken = (m: Measured): boolean => m.meant === undefined && verdictOf(ends.get(m.check)!, [m]).kind === 'broken'
/** The same at the same place, and of words in the same colours. */
const same = ({ check, at, like, say }: Measured): string => JSON.stringify([check, at, like ?? say])

/** Of several lines at one place that say the same, the first. */
export function fresh(before: readonly Measured[], after: readonly Measured[]): Measured[] {
  const known = new Set(before.filter(broken).map(same))
  return after.filter(m => {
    if (!broken(m) || known.has(same(m))) return false
    known.add(same(m))
    return true
  })
}
