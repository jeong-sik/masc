// Words and boxes that came to reach out of their column.
import { ALIGNED, bounded, type Broken, type Chains, kept, SEEN } from './edges.ts'
import type { Laid, One, Thing } from './laid.ts'

/** Words are seen as far as they are written, however wide what they stand in is. */
const rightOf = (one: One): number => (one.lined && !bounded(one) ? one.lined.right : one.node!.x + one.node!.w)

/** What ends further to the right than all that stands above and below it, and did not before. */
export function beyond(laid: Laid, { of }: Chains): Broken[] {
  const all = kept(laid.things, 'x').map(({ thing, was }) => ({ thing, was, left: thing.was!.node!.x, ended: rightOf(thing.was!), ends: rightOf(thing.is!) }))
  return all.flatMap((a): Broken[] => {
    if (a.ends - a.ended < SEEN) return []
    const apart = (b: Thing) => !of(b).includes(a.thing) && !of(a.thing).includes(b)
    const stacked = all.filter(b => b.left < a.ended && a.left < b.ended && Math.max(b.was.from - a.was.to, a.was.from - b.was.to) >= -ALIGNED && apart(b.thing))
    // Its column is the nearest that holds two more.
    for (const h of [...of(a.thing).slice(1), undefined]) {
      const column = stacked.filter(b => !h || of(b.thing).includes(h))
      if (column.length < 2) continue
      const furthest = column.reduce((most, b) => (b.ends > most.ends ? b : most)), far = a.ends - furthest.ends
      return far >= SEEN && a.ended <= Math.max(...column.map(b => b.ended)) + ALIGNED ? [{ side: 'right', a: a.thing, b: furthest.thing, both: Math.abs(furthest.ends - furthest.ended) > ALIGNED, far, more: 0, beyond: true }] : []
    }
    return []
  })
}
