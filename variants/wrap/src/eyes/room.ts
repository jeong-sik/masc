// The places of a picture with nothing on them: one colour from side to side.
// A page can keep every promise and leave half of a wide screen empty.
// Only places count that are wide and high enough, since the margin beside a
// long page can take more room than any of them. The margins of something that
// stands in the middle do not, however wide they are.
import type { Pixels } from './png.ts'

/** A picture is looked at in squares of so many pixels. */
const SQUARE = 8

export interface Room { readonly x: number; readonly y: number; readonly width: number; readonly height: number }

const coloursOf = ({ width, channels, data }: Pixels) => (x: number, y: number): number => { const at = (y * width + x) * channels; return data[at]! << 16 | data[at + 1]! << 8 | data[at + 2]! }

/** The largest place that is at least so wide and high. */
export function largestRoom(picture: Pixels, least: Pick<Room, 'width' | 'height'>): Room | undefined {
  const { width, height } = picture, colourAt = coloursOf(picture)
  const columns = Math.floor(width / SQUARE), rows = Math.floor(height / SQUARE), colours = new Int32Array(columns * rows)
  /** The colour of a square that has only one. */
  const only = (column: number, row: number): number => {
    const left = column * SQUARE, top = row * SQUARE, colour = colourAt(left, top)
    for (let y = top; y < top + SQUARE; y++) for (let x = left; x < left + SQUARE; x++) if (colourAt(x, y) !== colour) return -1
    return colour
  }
  for (let row = 0; row < rows; row++) for (let column = 0; column < columns; column++) colours[row * columns + column] = only(column, row)

  /** The same place on the other side is as empty. What stands between the two can begin within a square, so the inner one is passed over. */
  const isMargin = (from: number, to: number, top: number, bottom: number): boolean => {
    const isLeft = to * 2 <= columns, colour = colours[bottom * columns + from]
    if (!isLeft && from * 2 < columns) return false
    const first = columns - to + (isLeft ? 1 : 0), last = columns - from - (isLeft ? 0 : 1)
    for (let row = top; row <= bottom; row++) for (let column = first; column < last; column++) if (colours[row * columns + column] !== colour) return false
    return true
  }

  let best = { x: 0, y: 0, width: 0, height: 0 }
  /** How many squares, from this row upwards, have the colour of the one in it. */
  const tall = new Int32Array(columns)
  for (let row = 0; row < rows; row++) {
    const colour = (column: number) => (column < columns ? colours[row * columns + column]! : -1)
    // The rectangles that end in this row, each as far to the left as it goes. They grow in height.
    let open: { readonly from: number; readonly tall: number }[] = []
    for (let column = 0; column <= columns; column++) {
      const is = colour(column), high = is < 0 ? 0 : tall[column] = row && colours[(row - 1) * columns + column] === is ? tall[column]! + 1 : 1, other = is < 0 || (column > 0 && colour(column - 1) !== is)
      let from = column
      for (let last = open.at(-1); last && (other || last.tall >= high); last = open.at(-1)) {
        open.pop()
        const wide = column - last.from, top = row + 1 - last.tall, isEnough = wide * SQUARE >= least.width && last.tall * SQUARE >= least.height
        if (isEnough && last.tall * wide > best.width * best.height && !isMargin(last.from, column, top, row)) best = { x: last.from, y: top, width: wide, height: last.tall }
        if (!other) from = last.from
      }
      if (high) open.push({ from, tall: high })
    }
  }
  return best.width ? { x: best.x * SQUARE, y: best.y * SQUARE, width: best.width * SQUARE, height: best.height * SQUARE } : undefined
}

/**
 * Where the last thing on a page ends, if the screen is empty from there on. That place has to be higher than any
 * empty one above, by so many rows: what stands in the middle, also of what a head leaves, has its margins there.
 */
export function endOf(picture: Pixels, screen: number, more: number): number | undefined {
  const { width, height } = picture, colourAt = coloursOf(picture)
  /** The first of the rows before this one that have a single colour, and all the same. */
  const startOf = (next: number): number => {
    const ground = colourAt(0, next - 1)
    for (let y = next - 1; y >= 0; y--) for (let x = 0; x < width; x++) if (colourAt(x, y) !== ground) return y + 1
    return 0
  }
  const end = startOf(height)
  if (!end || screen - end < more) return undefined
  let highest = 0
  for (let y = end; y > 0;) {
    const start = startOf(y)
    highest = Math.max(highest, y - start)
    y = Math.min(start, y - 1)
  }
  return screen - end - highest >= more ? end : undefined
}
