// What came out otherwise in the second of two drawings.
import type { Answers, Changed } from '../protocol.ts'
import type { Remembered } from '../remember.ts'

export function differ(before: readonly Remembered[], after: readonly Remembered[], marks: readonly (readonly [string, string])[] | undefined): Answers['differ'] {
  const changes = after.flatMap((now, i): Changed[] => {
    const was = before[i]
    if (!was) return []
    const old = new Map(was.nodes.map(n => [n.mark, n])), first = new Map(marks?.map(([b, a]) => [a, b]))
    return now.nodes.flatMap((n): Changed[] => {
      const o = old.get(first.get(n.mark) ?? n.mark)
      if (!o) return [{ key: `${n.mark} new`, because: [], say: `${now.frame}: ${n.mark} is new` }]
      return o.x === n.x && o.y === n.y && o.w === n.w && o.h === n.h ? [] : [{ key: `${n.mark} place`, because: [], say: `${now.frame}: ${n.mark} lies at ${n.x} ${n.y}, ${n.w}x${n.h}px; it was at ${o.x} ${o.y}, ${o.w}x${o.h}px` }]
    })
  })
  return { changes: [...new Map(changes.map(c => [c.key, c])).values()], same: [] }
}
