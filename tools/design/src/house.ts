// What every drawing promises from the start, with all that was measured. The
// same thing at two sizes of screen is one reading, by the worse of the two. It
// says where it goes wrong when that is not at every size, or on every page.
import { CHECKS, type Measured } from './eyes/checks.ts'
import type { Seen } from './eyes/look.ts'
import { apart } from './frames.ts'
import { pageIn } from './page-name.ts'
import type { Bound, Reading } from './protocol.ts'
import { toNumber } from './share.ts'
import { verdictOf } from './verdict.ts'

const same = ({ say, like, meant }: Measured) => JSON.stringify([like ?? say, meant])

export const house = (seen: readonly Pick<Seen, 'frame' | 'measured'>[]): Bound[] => CHECKS.map(({ check, text, low, high }) => {
  const all = seen.flatMap(({ frame, measured }) => measured.filter(m => m.check === check).map(m => ({ m, frame }))), ends = { ...(low ? { low } : {}), ...(high ? { high } : {}) }
  const rank = ({ value }: Pick<Reading, 'value'>) => (value[1] > 0 ? toNumber(value) : low ? -Infinity : Infinity)
  const worse = (a: Pick<Reading, 'value'>, b: Pick<Reading, 'value'>) => (low ? rank(a) - rank(b) : rank(b) - rank(a))
  const readings = [...Map.groupBy(all, ({ m }) => same(m)).values()].map((here): Reading => {
    const { value, say, meant } = here.toSorted((a, b) => worse(a.m, b.m))[0]!.m, bad = here.filter(({ m }) => verdictOf(ends, [m]).kind === 'broken')
    // What stands on one page can be nowhere else, and its place says which one that is.
    const pages = new Set(here.map(({ m: { at } }) => at && pageIn(at))), [own] = pages, where = seen.map(({ frame }) => frame).filter(({ page }) => pages.size > 1 || own === undefined || page === own)
    const at = apart((bad.length ? bad : here).map(({ frame }) => frame), where)
    return { value, say: say && at.length ? `${at.join(', ')}: ${say}` : say, ...(meant === undefined ? {} : { meant }) }
  })
  return { text, sort: 'house', ...ends, readings: readings.sort(worse) }
})
