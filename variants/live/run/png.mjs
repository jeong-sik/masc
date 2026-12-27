// Writes a picture of eight bits a channel, RGB, from what `paint(x, y)` gives for each point.
import { crc32, deflateSync } from 'node:zlib'

const piece = (type, body) => {
  const head = Buffer.alloc(8), tail = Buffer.alloc(4)
  head.writeUInt32BE(body.length)
  head.write(type, 4, 'latin1')
  tail.writeUInt32BE(crc32(body, crc32(Buffer.from(type, 'latin1'))))
  return Buffer.concat([head, body, tail])
}

export function png(width, height, paint) {
  const rows = Buffer.alloc((width * 3 + 1) * height), size = Buffer.alloc(13)
  let at = 0
  for (let y = 0; y < height; y++) {
    rows[at++] = 0
    for (let x = 0; x < width; x++) for (const part of paint(x, y)) rows[at++] = Math.max(0, Math.min(255, Math.round(part)))
  }
  size.writeUInt32BE(width)
  size.writeUInt32BE(height, 4)
  size[8] = 8
  size[9] = 2
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), piece('IHDR', size), piece('IDAT', deflateSync(rows)), piece('IEND', Buffer.alloc(0))])
}
