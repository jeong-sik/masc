/** The cable in the hand: a rope with weight. One end sits in its jack, the other follows the hand, or falls. */

import type { Point } from './cables'

const NODES = 26
const GRAVITY = 2600
const DRAG = 0.985
const STIFF = 14
const STEP = 1 / 120
/** How fast a rope that was let go is drawn back into its jack, in lengths a second. */
const REEL = 3.4

export interface Rope {
  /** Moves the rope on. False when it has come to rest, or is drawn in. */
  readonly step: (seconds: number, from: Point, to: Point | null) => boolean
  readonly path: () => readonly Point[]
  readonly gone: () => boolean
}

export function ropeFrom(from: Point, to: Point): Rope {
  const now = Array.from({ length: NODES }, (_, i): [number, number] => { const u = i / (NODES - 1); return [from[0] + (to[0] - from[0]) * u, from[1] + (to[1] - from[1]) * u] })
  const was = now.map(([x, y]): [number, number] => [x, y])
  let long = 60, over = 0, reeled = 1
  const tick = (a: Point, b: Point | null) => {
    if (b === null) reeled = Math.max(0, reeled - REEL * STEP)
    else long += (Math.hypot(b[0] - a[0], b[1] - a[1]) * 1.12 + 70 - long) * 0.12
    const link = long * reeled / (NODES - 1)
    now.forEach((p, i) => {
      const q = was[i]
      if (q === undefined) return
      const vx = (p[0] - q[0]) * DRAG, vy = (p[1] - q[1]) * DRAG
      q[0] = p[0]; q[1] = p[1]
      p[0] += vx; p[1] += vy + GRAVITY * STEP * STEP
    })
    for (let k = 0; k < STIFF; k++) {
      const first = now[0], last = now[NODES - 1]
      if (first === undefined || last === undefined) return
      first[0] = a[0]; first[1] = a[1]
      if (b !== null) { last[0] = b[0]; last[1] = b[1] }
      for (let i = 1; i < NODES; i++) {
        const p = now[i - 1], q = now[i]
        if (p === undefined || q === undefined) continue
        const dx = q[0] - p[0], dy = q[1] - p[1], d = Math.hypot(dx, dy) || 1, off = (d - link) / d / 2
        if (d <= link) continue
        p[0] += dx * off; p[1] += dy * off; q[0] -= dx * off; q[1] -= dy * off
      }
    }
    const first = now[0], last = now[NODES - 1]
    if (first !== undefined) { first[0] = a[0]; first[1] = a[1] }
    if (last !== undefined && b !== null) { last[0] = b[0]; last[1] = b[1] }
  }
  return {
    step(seconds, a, b) {
      over = Math.min(0.1, over + seconds)
      // The clock of a stage at rest stands still: the first frame has no time in it, and asks for the next.
      if (over < STEP) return true
      while (over >= STEP) { tick(a, b); over -= STEP }
      return reeled > 0 && now.some(([x, y], i) => { const q = was[i]; return q !== undefined && Math.hypot(x - q[0], y - q[1]) > 0.03 })
    },
    path: () => now,
    gone: () => reeled <= 0,
  }
}
