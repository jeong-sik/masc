// What every drawing promises from the start, with all that was measured. The
// same thing at two sizes of screen is one reading, by the worse of the two.
import { CHECKS, type Measured } from './eyes/checks.ts'
import type { Seen } from './eyes/look.ts'
import { nameOf } from './frames.ts'
import type { Bound, Reading } from './protocol.ts'
import { toNumber } from './share.ts'

const same = ({ say, like, meant }: Measured) => JSON.stringify([like ?? say, meant])

export const house = (seen: readonly Seen[]): Bound[] => CHECKS.map(({ check, text, low, high }) => {
  const all = seen.flatMap(({ frame, measured }) => measured.filter(m => m.check === check).map(m => ({ m, frame: nameOf(frame) })))
  const worse = (a: Pick<Reading, 'value'>, b: Pick<Reading, 'value'>) => (low ? toNumber(a.value) - toNumber(b.value) : toNumber(b.value) - toNumber(a.value))
  const readings = [...Map.groupBy(all, ({ m }) => same(m)).values()].map((here): Reading => {
    const { value, say, meant } = here.toSorted((a, b) => worse(a.m, b.m))[0]!.m, frames = [...new Set(here.map(h => h.frame))]
    return { value, say: say && frames.length < seen.length ? `${frames.join(', ')}: ${say}` : say, ...(meant === undefined ? {} : { meant }) }
  })
  return { text, sort: 'house', ...(low ? { low } : {}), ...(high ? { high } : {}), readings: readings.sort(worse) }
})
