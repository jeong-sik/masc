/** The waterfront is a repeating, textured landscape. Decorative detail
 * has a fixed seed and never consumes workspace IDs or invents traffic. */
import type { Paint } from '../kit/canvas'
import { randomOf } from '../kit/seeds'
import { sheet } from '../kit/sheets'

type Pen = CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D
export const lights = ['#ff6980', '#4ce6fb', '#ff63c7', '#83ecac', '#ad99ff', '#ffbd51', '#93d4ff', '#bce869',
  '#ff9670', '#87ffef', '#e998ff', '#78a2ff', '#ffb5da', '#f9e984', '#ff7944', '#89cbff']
export const tone = (tint: number) => lights[tint % lights.length] ?? '#f9de9f'
export const fog = '#ffdb98'

export function quad(c: Pen, ink: string, x: number, y: number, dx: number, dy: number, sx: number, sy: number) {
  c.beginPath()
  c.moveTo(x, y)
  c.lineTo(x + dx, y + dy)
  c.lineTo(x + dx + sx, y + dy + sy)
  c.lineTo(x + sx, y + sy)
  c.closePath()
  c.fillStyle = ink
  c.fill()
}

export function halo(c: Pen, x: number, y: number, radius: number, tint: string) {
  const bloom = c.createRadialGradient(x, y, 0, x, y, radius)
  bloom.addColorStop(0, tint + 'ae')
  bloom.addColorStop(0.4, tint + '42')
  bloom.addColorStop(1, tint + '00')
  c.fillStyle = bloom
  c.fillRect(x - radius, y - radius, radius * 2, radius * 2)
}

/** Front corner at x,y. Two receding faces and a roof with a small parapet. */
export function building(c: Pen, x: number, y: number, w: number, h: number, top: string, line: string, night: boolean) {
  const r = w * 0.42
  quad(c, night ? '#28213c' : '#453453', x, y, -w, -r, 0, -h)
  quad(c, night ? '#14152b' : '#212039', x, y, w, -r, 0, -h)
  quad(c, top, x, y - h, -w, -r, w, -r)
  quad(c, '#3b365b', x, y - h - 1, -w * 0.77, -r * 0.8, w * 0.77, -r * 0.8)
  const size = w >= 12 ? 2.5 : 1.3
  for (const s of [-1, 1]) {
    quad(c, line, x, y - h, s * w, -r, 0, Math.min(1.4, w / 6))
    for (let i = 2; i < w - 1; i += size + 1.6) {
      for (let j = 4; j < h - 1; j += size + 1.4) {
        const k = Math.floor(i * 7 + j * 17 + h * 91 + s + w)
        if (k % (night ? 4 : 7) >= (night ? 1 : 5)) continue
        c.fillStyle = k % 3 ? line : fog
        c.fillRect(x + s * (i + size / 2) - size / 2, y - h - i * 0.42 + j, size * 0.7, size * 0.83)
      }
    }
  }
}

const W = 638, H = 416
function harbour() {
  const { canvas, context: c } = sheet(W, H)
  const rnd = randomOf('city.waterfront')
  const sea = c.createLinearGradient(0, 0, W * 0.26, H)
  sea.addColorStop(0, '#302346')
  sea.addColorStop(0.4, '#13233f')
  sea.addColorStop(0.76, '#1c2d49')
  sea.addColorStop(1, '#302346')
  c.fillStyle = sea
  c.fillRect(0, 0, W, H)
  for (let i = 0; i < 2200; i++) {
    c.fillStyle = i % 3 ? '#dee6ff15' : '#10203855'
    c.fillRect(rnd() * W, rnd() * H, 1 + rnd() * 14, 0.55 + rnd())
  }
  for (let i = 0; i < 82; i++) {
    const x = rnd() * W, y = rnd() * H, hue = tone(i)
    for (let j = 0; j < 8; j++) {
      c.fillStyle = hue + '49'
      c.fillRect(x - 5 + rnd() * 6, y + j * 3, rnd() * 9, 1)
    }
  }
  // Terraced city blocks on both banks of a meandering river.
  for (let j = -4; j <= 17; j++) for (let i = -1; i < 12; i++) {
    const x = i * 67 + (j % 2) * 32, y = j * 28
    if (Math.abs(y - (H * 0.49 + 44 * Math.sin(x * 2 * Math.PI / W))) < 38) continue
    const tint = tone(i + j + 17)
    quad(c, '#100e2b', x, y + 28, -61, -25, 61, -25)
    quad(c, '#57546a', x, y + 26, -60, -25, 60, -25)
    quad(c, '#29283b', x, y + 25, -59, -25, 59, -25)
    for (let k = -2; k <= 2; k++) {
      const u = x + 18 * k, v = y + Math.floor(13 * rnd()) - Math.abs(k) * 4
      if (rnd() < 0.28) {
        for (let m = 0; m < 4; m++) {
          const cx = u + rnd() * 12 - 6, cy = v + rnd() * 7 - 4
          c.fillStyle = '#11182f'
          c.fillRect(cx, cy - 3, 1, 7)
          c.beginPath()
          c.moveTo(cx - 4, cy)
          c.lineTo(cx, cy - 12)
          c.lineTo(cx + 4, cy)
          c.fillStyle = m % 2 ? '#337170' : '#16404b'
          c.fill()
        }
      } else building(c, u, v, 4 + rnd() * 6, 4 + rnd() * 24, '#736688', rnd() > 0.45 ? tint : fog, true)
    }
    for (let n = 0; n <= 12; n++) {
      c.fillStyle = n % 5 === 0 ? tint : fog
      c.fillRect(x - 52 + n * 9, y + 22 - Math.abs(n - 6) * 3.9, 2.2, 1.5)
    }
    if (rnd() < 0.3) halo(c, x, y - 11, 27, tint)
  }
  for (let i = 0; i < 6; i++) {
    const x = 12 + i * 108, y = H * 0.49 + 43 * Math.sin(x * 2 * Math.PI / W) + rnd() * 28 - 14
    quad(c, '#bf917f', x - 3, y, 13, -5, 5, 3)
    quad(c, '#fff1ad', x - 3, y - 2, 13, -5, 5, 3)
    c.fillStyle = '#ffe093'
    c.fillRect(x + 4, y - 9, 1, 5)
  }
  c.fillStyle = '#120d2e63'
  c.fillRect(0, 0, W, H)
  return canvas
}

export function land() {
  let pattern: CanvasPattern | null = null
  return ({ c, top, width, height }: Paint) => {
    pattern ??= c.createPattern(harbour(), 'repeat')
    c.fillStyle = pattern ?? '#1b1735'
    c.fillRect(0, top, width, height)
    const haze = c.createLinearGradient(0, top, 0, top + height)
    haze.addColorStop(0, '#21122dbd')
    haze.addColorStop(0.35, '#70264926')
    haze.addColorStop(0.85, '#231a510c')
    haze.addColorStop(1, '#140e375e')
    c.fillStyle = haze
    c.fillRect(0, top, width, height)
  }
}
