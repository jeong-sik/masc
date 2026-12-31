// What goes wrong in a drawing that was well in another one of the same page.
import { CHECKS, type Measured } from './eyes/checks.ts'
import type { Seen } from './eyes/look.ts'
import type { Keep, Measure } from './foundation.ts'
import { hold } from './promises.ts'
import type { Values } from './values.ts'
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

/** What is measured at one place, such as the smallest letters. All else is summed up over the page. */
const AT_ONE_PLACE: ReadonlySet<Measure> = new Set(['smallest', 'touch', 'lead', 'radius', 'nest', 'motion'])

/** What was measured where a promise is broken, by the text of the promise. */
export type Broken = ReadonlyMap<string, string>

/**
 * The promises of a foundation that only the second drawing breaks. Nobody
 * meets a page with all of its links under the pointer, or with four times as
 * many things as it has, so what is summed up over such a page says nothing.
 */
export function brokenNow(promises: readonly Keep[], values: Values, before: Seen, after: Seen, isMet: boolean): Broken {
  const held = promises.filter(({ measure }) => isMet || AT_ONE_PLACE.has(measure))
  const brokenIn = (seen: Seen) => new Map(hold(held, values, [seen]).flatMap((bound): [string, string][] => {
    const verdict = verdictOf(bound, bound.readings)
    return verdict.kind === 'broken' ? verdict.by.map(({ say }) => [bound.text, say]) : []
  }))
  const known = brokenIn(before)
  return new Map([...brokenIn(after)].filter(([promise]) => !known.has(promise)))
}
export const sayBroken = (broken: Broken): string[] => [...broken].map(([promise, say]) => `keep ${promise} is broken: ${say}`)
