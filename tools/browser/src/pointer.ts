// The mouse on its way to where a script puts it. The SDK sets it down there at
// once. A person's hand passes what lies between, and a page can count on that.
export interface Point { x: number; y: number }

/** One step for each frame that a screen shows. */
export const STEP_MS = 16
const MS_PER_PIXEL = 0.5
const LONGEST_MS = 300

/** Where no element of a page is. */
export const OUTSIDE: Point = { x: -1, y: -1 }

/** Where the mouse comes from in a page that it has not been in: not far off, and inside the page however small that is. */
export const entry = ({ x, y }: Point): Point => ({ x: x * 0.75, y: y * 0.75 })

/** The points on the way, without both ends. They lie close together at the ends, where a hand is slow. */
export function between(from: Point, to: Point): Point[] {
  const steps = Math.floor(Math.min(LONGEST_MS, Math.hypot(to.x - from.x, to.y - from.y) * MS_PER_PIXEL) / STEP_MS)
  return Array.from({ length: Math.max(0, steps - 1) }, (_, step) => {
    const time = (step + 1) / steps, gone = time * time * (3 - 2 * time)
    return { x: from.x + (to.x - from.x) * gone, y: from.y + (to.y - from.y) * gone }
  })
}
