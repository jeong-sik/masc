// What every drawing promises from the start, with all that was measured. The
// same thing at two sizes of screen is one reading, by the worse of the two. It
// says where it goes wrong when that is not at every size.
import { CHECKS, type Measured } from './eyes/checks.ts'
import type { Seen } from './eyes/look.ts'
import type { Placed } from './eyes/nodes.ts'
import { nameOf } from './frames.ts'
import type { Bound, Reading, Spot } from './protocol.ts'
import { toNumber } from './share.ts'
import { verdictOf } from './verdict.ts'

type Looked = Pick<Seen, 'frame' | 'measured'> & { readonly nodes: readonly Pick<Placed, 'mark' | 'x' | 'y' | 'w' | 'h'>[] }

const same = ({ say, like, meant }: Measured) => JSON.stringify([like ?? say, meant])

export function house(seen: readonly Looked[]): Bound[] {
  const boxes = new Map(seen.map(({ frame, nodes }) => [nameOf(frame), new Map(nodes.map(node => [node.mark, node]))]))
  const spotOf = ({ at }: Measured, frame: string): Spot | undefined => {
    const box = at === undefined ? undefined : boxes.get(frame)?.get(at)
    return box?.w && box.h ? { frame, x: box.x, y: box.y, width: box.w, height: box.h } : undefined
  }
  return CHECKS.map(({ check, text, low, high }) => {
    const all = seen.flatMap(({ frame, measured }) => measured.filter(m => m.check === check).map(m => ({ m, frame: nameOf(frame) }))), ends = { ...(low ? { low } : {}), ...(high ? { high } : {}) }
    const rank = ({ value }: Pick<Reading, 'value'>) => (value[1] > 0 ? toNumber(value) : low ? -Infinity : Infinity)
    const worse = (a: Pick<Reading, 'value'>, b: Pick<Reading, 'value'>) => (low ? rank(a) - rank(b) : rank(b) - rank(a))
    const readings = [...Map.groupBy(all, ({ m }) => same(m)).values()].map((here): Reading => {
      const { value, say, meant } = here.toSorted((a, b) => worse(a.m, b.m))[0]!.m, bad = here.filter(({ m }) => verdictOf(ends, [m]).kind === 'broken')
      const frames = [...new Set((bad.length ? bad : here).map(h => h.frame))], spots = meant === undefined ? bad.flatMap(({ m, frame }) => spotOf(m, frame) ?? []) : []
      return { value, say: say && frames.length < seen.length ? `${frames.join(', ')}: ${say}` : say, ...(meant === undefined ? {} : { meant }), ...(spots.length ? { spots } : {}) }
    })
    return { text, check, sort: 'house', ...ends, readings: readings.sort(worse) }
  })
}
