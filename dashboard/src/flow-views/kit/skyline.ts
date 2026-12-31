/** What already stands on a page, seen from below. The next things rise until they would touch it. */
import type { Box } from '../look'

const STEP = 8

export interface Skyline {
  /** How far down these must go to stand clear of all that is there. */
  readonly drop: (boxes: readonly Box[]) => number
  readonly put: (boxes: readonly Box[]) => void
  readonly bottom: () => number
}

export function skylineIn(room: Pick<Box, 'x' | 'y' | 'width'>, apart: number): Skyline {
  const low = new Array<number>(Math.ceil(room.width / STEP) + 1).fill(room.y - apart)
  const along = (box: Box, each: (at: number) => void) => {
    const last = Math.min(low.length - 1, Math.floor((box.x + box.width - room.x) / STEP))
    for (let i = Math.max(0, Math.floor((box.x - room.x) / STEP)); i <= last; i++) each(i)
  }
  let used = false
  return {
    drop(boxes) {
      let down = -Infinity
      for (const box of boxes) along(box, i => { down = Math.max(down, (low[i] ?? 0) + apart - box.y) })
      return down
    },
    put(boxes) {
      used ||= boxes.length > 0
      for (const box of boxes) along(box, i => { low[i] = Math.max(low[i] ?? 0, box.y + box.height) })
    },
    bottom: () => used ? Math.max(...low) : room.y,
  }
}
