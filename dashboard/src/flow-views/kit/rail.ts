/** Geometry helpers for sheet layouts. Never infer a connection from proximity. */
import type { Box } from '../look'
import type { SceneAsk } from '../scene'
import type { Region } from './canvas'
import { rect } from './canvas-words'

/** As many signs as the measured column can carry, with all remaining
 * questions immediately underneath. No truncation of the interaction list. */
export function notices(asks: readonly SceneAsk[] | null, room: Box, minWidth: number, gap: number) {
  const across = Math.max(1, Math.floor((room.width + gap) / (minWidth + gap)))
  const occupied = asks?.length ?? 0
  const rows = Math.ceil(occupied / across)
  const regions: Region[] = (asks ?? []).map((ask, index) => {
    const row = Math.floor(index / across)
    const n = Math.min(across, occupied - row * across)
    const width = (room.width - (n - 1) * gap) / n
    return { kind: 'ask', ask, ...rect(room.x + index % across * (width + gap), room.y + row * (room.height + gap), width, room.height) }
  })
  return { regions, height: Math.max(0, rows * (room.height + gap) - gap) }
}

export interface Point { readonly x: number; readonly y: number }

/** A cubic Bézier with horizontal tangents at the two stops. */
export function between(a: Point, b: Point, t: number): Point {
  const u = 1 - t, mid = (a.x + b.x) / 2
  return {
    x: a.x * u ** 3 + mid * 3 * t * u + b.x * t ** 3,
    y: a.y + (b.y - a.y) * t * t * (3 - 2 * t),
  }
}

export function bend(c: CanvasRenderingContext2D, a: Point, b: Point) {
  const mid = (a.x + b.x) / 2
  c.bezierCurveTo(mid, a.y, mid, b.y, b.x, b.y)
}
