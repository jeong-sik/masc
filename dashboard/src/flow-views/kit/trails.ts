/** Ways as rows of points. */
import type { Point } from './rail'

/** Points at equal steps along a way. */
export function stepsAlong(way: readonly Point[], step: number): Point[] {
  const first = way[0]
  if (!first) return []
  const steps = [first]
  let left = step
  for (let i = 1; i < way.length; i++) {
    let from = way[i - 1]
    const to = way[i]
    if (!from || !to) continue
    let length = Math.hypot(to.x - from.x, to.y - from.y)
    while (length >= left && length > 0) {
      const t = left / length
      from = { x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t }
      steps.push(from)
      length -= left
      left = step
    }
    left -= length
  }
  return steps
}
