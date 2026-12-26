// The largest place of a picture with nothing on it: one colour from side to
// side. A page can keep every promise and leave half of a wide screen empty.
// Only places count that are wide and high enough, since the margin beside a
// long page can take more room than any of them.
import type { Pixels } from './png.ts'

/** A picture is looked at in squares of so many pixels. */
const SQUARE = 8

export interface Room { readonly x: number; readonly y: number; readonly width: number; readonly height: number }

export function largestRoom({ width, height, channels, data }: Pixels, least: Pick<Room, 'width' | 'height'>): Room | undefined {
  const columns = Math.floor(width / SQUARE), rows = Math.floor(height / SQUARE), colours = new Int32Array(columns * rows)
  const colourAt = (x: number, y: number) => { const at = (y * width + x) * channels; return data[at]! << 16 | data[at + 1]! << 8 | data[at + 2]! }
  /** The colour of a square that has only one. */
  const only = (column: number, row: number): number => {
    const left = column * SQUARE, top = row * SQUARE, colour = colourAt(left, top)
    for (let y = top; y < top + SQUARE; y++) for (let x = left; x < left + SQUARE; x++) if (colourAt(x, y) !== colour) return -1
    return colour
  }
  for (let row = 0; row < rows; row++) for (let column = 0; column < columns; column++) colours[row * columns + column] = only(column, row)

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
        const wide = column - last.from, isEnough = wide * SQUARE >= least.width && last.tall * SQUARE >= least.height
        if (isEnough && last.tall * wide > best.width * best.height) best = { x: last.from, y: row + 1 - last.tall, width: wide, height: last.tall }
        if (!other) from = last.from
      }
      if (high) open.push({ from, tall: high })
    }
  }
  return best.width ? { x: best.x * SQUARE, y: best.y * SQUARE, width: best.width * SQUARE, height: best.height * SQUARE } : undefined
}
