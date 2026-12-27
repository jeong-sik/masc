// The pictures that lie in the shared folder, made here, and a look into those
// that come back.
import { crc32, deflateSync } from 'node:zlib'

type Colour = readonly [number, number, number, number]
const NOTHING: Colour = [0, 0, 0, 0]

function png(width: number, height: number, at: (x: number, y: number) => Colour): Buffer {
  const row = width * 4 + 1, rows = Buffer.alloc(row * height)
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) rows.set(at(x + 0.5, y + 0.5), y * row + 1 + x * 4)
  const chunk = (kind: string, data: Buffer) => {
    const named = Buffer.concat([Buffer.from(kind, 'latin1'), data]), whole = Buffer.alloc(named.length + 8)
    whole.writeUInt32BE(data.length, 0)
    named.copy(whole, 4)
    whole.writeUInt32BE(crc32(named), named.length + 4)
    return whole
  }
  const head = Buffer.alloc(13)
  head.writeUInt32BE(width, 0)
  head.writeUInt32BE(height, 4)
  head.set([8, 6, 0, 0, 0], 8)   // Eight bits for each of red, green, blue and alpha.
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', head), chunk('IDAT', deflateSync(rows)), chunk('IEND', Buffer.alloc(0))])
}

export interface Hour { readonly sky: Colour; readonly sea: Colour; readonly light: Colour }
export const DAY: Hour = { sky: [176, 208, 218, 255], sea: [36, 86, 112, 255], light: [255, 236, 170, 255] }
export const NIGHT: Hour = { sky: [20, 28, 58, 255], sea: [10, 16, 34, 255], light: [255, 214, 92, 255] }

/** A stamp with a lighthouse on it. */
export function stamp({ sky, sea, light }: Hour): Buffer {
  const width = 264, height = 336, paper: Colour = [251, 247, 234, 255], red: Colour = [179, 38, 30, 255]
  const hole = 7, step = 24, margin = 22, middle = width / 2, top = 118, foot = 252
  const toHole = (along: number) => Math.abs((along % step) - step / 2)
  return png(width, height, (x, y) => {
    const side = Math.min(x, width - x), end = Math.min(y, height - y), off = Math.abs(x - middle)
    if (Math.hypot(toHole(y), side) < hole || Math.hypot(toHole(x), end) < hole) return NOTHING
    if (side < margin || end < margin) return paper
    if (y >= foot) return (y + Math.sin(x / 11) * 3) % 18 < 3 ? sky : sea
    if (y >= top && off < 13 + (y - top) / 11) return Math.floor((y - top) / 27) % 2 ? paper : red
    if (y >= top - 22 && y < top && off < 10) return light
    if (y >= top - 40 && y < top - 22 && off < (y - top + 40) * 0.8) return red
    return x > middle + 10 && Math.abs(y - top + 11) < (x - middle) * 0.2 ? light : sky
  })
}

/** How large the picture of a WebP file is, or what is wrong with the file. */
export function sizeOfWebp(file: Buffer): { readonly width: number; readonly height: number } | string {
  const word = (at: number) => file.toString('latin1', at, at + 4)
  if (file.length < 30 || word(0) !== 'RIFF' || word(8) !== 'WEBP') return `its ${file.length} bytes do not begin as a WebP file does`
  if (file.readUInt32LE(4) + 8 !== file.length) return `it says that it has ${file.readUInt32LE(4) + 8} bytes, and it has ${file.length}`
  let at = 12
  while (at + 8 <= file.length) { const size = file.readUInt32LE(at + 4); at += 8 + size + (size % 2) }
  if (at !== file.length) return 'its last part is cut off'
  switch (word(12)) {
    case 'VP8X': return { width: file.readUIntLE(24, 3) + 1, height: file.readUIntLE(27, 3) + 1 }
    case 'VP8 ': return { width: file.readUInt16LE(26) & 0x3fff, height: file.readUInt16LE(28) & 0x3fff }
    case 'VP8L': { const bits = file.readUInt32LE(21); return { width: (bits & 0x3fff) + 1, height: ((bits >>> 14) & 0x3fff) + 1 } }
    default: return `it begins with a part "${word(12)}"`
  }
}
