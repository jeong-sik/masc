// The places of a picture with nothing on them: one colour from side to side.
// A page can keep every promise and leave half of a wide screen empty.
// Only places count that are wide and high enough, since the margin beside a
// long page can take more room than any of them. What is as empty on the other
// side of the page is its margin, and no part of a place, however wide it is.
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

  /** A place without the margin at its outer side. What stands between the two margins can begin within a square, so one that is left alone is none. */
  const inside = (from: number, to: number, top: number, bottom: number): Pick<Room, 'x' | 'width'> => {
    const isRight = columns - to <= from, colour = colours[bottom * columns + from]
    const isBare = (column: number): boolean => { for (let row = top; row <= bottom; row++) if (colours[row * columns + column] !== colour) return false; return true }
    let margin = 0
    for (; margin < to - from; margin++) {
      const other = isRight ? columns - to + margin : columns - 1 - from - margin
      if ((other >= from && other < to) || !isBare(other)) break
    }
    const width = to - from - margin
    return { x: isRight ? from : from + margin, width: width > 1 ? width : 0 }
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
        const { from: start, tall: height } = last, top = row + 1 - height
        const isMore = (width: number) => width * SQUARE >= least.width && height * SQUARE >= least.height && width * height > best.width * best.height
        if (isMore(column - start)) {
          const { x, width } = inside(start, column, top, row)
          if (isMore(width)) best = { x, y: top, width, height }
        }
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
