// A picture as hashes, one for each tile of it. Equal hashes are equal to the
// pixel, which no picture that was encoded with a loss can tell. They are taken
// at full size: a picture of half the size is not the same twice, since Chromium
// shrinks some of what it has painted and paints the rest anew.
import type { Region } from './look.ts'
import type { Pixels } from './png.ts'

/** The side of a tile, in px of the page. */
export const TILE = 32

export interface Prints {
  readonly columns: number
  /** The hashes of 32 bits, row by row, in base64. */
  readonly tiles: string
}

/** Of a picture that nobody took. Held against each other, two of these differ nowhere. */
export const UNTAKEN: Prints = { columns: 1, tiles: '' }

/** Those of FNV-1a. */
const PRIME = 0x01000193, SEED = 0x811c9dc5

export function prints({ width, height, channels, data }: Pixels): Prints {
  const columns = Math.ceil(width / TILE), tiles = new Uint32Array(columns * Math.ceil(height / TILE)).fill(SEED)
  for (let y = 0; y < height; y++) for (let column = 0; column < columns; column++) {
    const tile = Math.floor(y / TILE) * columns + column, left = column * TILE, right = Math.min(width, left + TILE)
    let hash = tiles[tile]!
    for (let x = left, at = (y * width + left) * channels; x < right; x++, at += channels) {
      hash = Math.imul(hash ^ (data[at]! | data[at + 1]! << 8 | data[at + 2]! << 16), PRIME)
      hash ^= hash >>> 15
    }
    tiles[tile] = hash
  }
  return { columns, tiles: Buffer.from(tiles.buffer).toString('base64') }
}

export const hashes = ({ tiles }: Prints): Uint32Array => { const bytes = Buffer.from(tiles, 'base64'); return new Uint32Array(Uint8Array.from(bytes).buffer) }

/** Whether a place looks the same in two pictures of one page, with all of the tiles that it touches. */
export function sameAt(before: Prints, after: Prints, { x, y, width, height }: Region): boolean {
  const was = hashes(before), is = hashes(after), { columns } = before, tileAt = (at: number) => Math.max(0, Math.floor(at / TILE)), end = Math.min(columns - 1, tileAt(x + width))
  for (let row = tileAt(y); row <= tileAt(y + height); row++) for (let column = tileAt(x); column <= end; column++) {
    if (was[row * columns + column] !== is[row * columns + column]) return false
  }
  return true
}
