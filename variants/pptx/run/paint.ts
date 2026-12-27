// Small pictures without a browser: a PNG point by point, and the soft edge that CSS gives a shadow.
import { crc32, deflateSync } from 'node:zlib'

type Point = readonly [red: number, green: number, blue: number, alpha: number]
export function png(width: number, height: number, at: (x: number, y: number) => Point): Buffer {
  const rows = Buffer.alloc(height * (1 + 4 * width))
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) for (const [i, v] of at(x + 0.5, y + 0.5).entries()) rows[y * (1 + 4 * width) + 1 + 4 * x + i] = Math.round(v)
  const chunk = (name: string, data: Buffer) => { const whole = Buffer.concat([Buffer.alloc(4), Buffer.from(name), data, Buffer.alloc(4)]); whole.writeUInt32BE(data.length, 0); whole.writeUInt32BE(crc32(whole.subarray(4, -4)), whole.length - 4); return whole }
  const head = Buffer.alloc(13); head.writeUInt32BE(width, 0); head.writeUInt32BE(height, 4); head.set([8, 6, 0, 0, 0], 8)
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', deflateSync(rows)), chunk('IEND', Buffer.alloc(0))])
}

/** The error function (Abramowitz and Stegun, 7.1.26), and how much of a bell lies before `x`. */
const erf = (x: number) => { const t = 1 / (1 + 0.3275911 * Math.abs(x)), y = 1 - ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * Math.exp(-x * x); return x < 0 ? -y : y }
const before = (x: number, spread: number) => (1 + erf(x / (spread * Math.SQRT2))) / 2
/** How dark the shadow of a box is that CSS blurs by `blur`: a bell half as wide (css-backgrounds-3, 6.1). */
export const shadeOf = (blur: number, w: number, h: number) => (x: number, y: number): number => (before(x, blur / 2) - before(x - w, blur / 2)) * (before(y, blur / 2) - before(y - h, blur / 2))
