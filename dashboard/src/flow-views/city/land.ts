/** Houses and light, as every island uses them. */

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
