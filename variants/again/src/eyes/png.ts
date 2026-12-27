// Pixels of the pictures that Chromium takes: eight bits a channel, RGB or
// RGBA, not interlaced. A picture of any other kind is refused.
import { inflateSync } from 'node:zlib'

export interface Pixels { readonly width: number; readonly height: number; readonly channels: 3 | 4; readonly data: Uint8Array }

const SIGNATURE = 8, RGB = 2, RGBA = 6

export function readPng(file: Buffer): Pixels {
  let at = SIGNATURE, width = 0, height = 0, channels: 3 | 4 = 4
  const packed: Buffer[] = []
  while (at < file.length) {
    const size = file.readUInt32BE(at), type = file.toString('latin1', at + 4, at + 8), body = file.subarray(at + 8, at + 8 + size)
    if (type === 'IHDR') {
      width = body.readUInt32BE(0); height = body.readUInt32BE(4)
      const depth = body[8], kind = body[9], interlaced = body[12]
      if (depth !== 8 || interlaced !== 0 || (kind !== RGB && kind !== RGBA)) throw new Error('a PNG of a kind that Chromium does not write')
      channels = kind === RGB ? 3 : 4
    } else if (type === 'IDAT') packed.push(body)
    at += size + 12
  }
  const raw = inflateSync(Buffer.concat(packed)), stride = width * channels, data = new Uint8Array(stride * height)
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)]!, from = y * (stride + 1) + 1, to = y * stride, up = to - stride
    switch (filter) {
      case 0: data.set(raw.subarray(from, from + stride), to); break
      case 1:
        for (let x = 0; x < stride; x++) data[to + x] = raw[from + x]! + (x >= channels ? data[to + x - channels]! : 0)
        break
      case 2:
        for (let x = 0; x < stride; x++) data[to + x] = raw[from + x]! + (y ? data[up + x]! : 0)
        break
      case 3:
        for (let x = 0; x < stride; x++) data[to + x] = raw[from + x]! + (((x >= channels ? data[to + x - channels]! : 0) + (y ? data[up + x]! : 0)) >> 1)
        break
      case 4:
        for (let x = 0; x < stride; x++) {
          const a = x >= channels ? data[to + x - channels]! : 0, b = y ? data[up + x]! : 0, c = x >= channels && y ? data[up + x - channels]! : 0
          const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c)
          data[to + x] = raw[from + x]! + (pa <= pb && pa <= pc ? a : pb <= pc ? b : c)
        }
        break
      default: throw new Error(`a PNG row with filter ${filter}`)
    }
  }
  return { width, height, channels, data }
}
