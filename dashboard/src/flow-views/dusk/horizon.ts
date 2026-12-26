import { disk } from '../kit/canvas-words'

type Pen = CanvasRenderingContext2D

/** A soft ellipse, with its own extent and no shadow outside the canvas. */
export function glow(c: Pen, x: number, y: number, rx: number, ry: number, tone: string) {
  c.save()
  c.translate(x, y)
  c.scale(rx, ry)
  const wash = c.createRadialGradient(0, 0, 0, 0, 0, 1)
  wash.addColorStop(0, tone)
  wash.addColorStop(1, tone.slice(0, 7) + '00')
  disk(c, 0, 0, 1, wash)
  c.restore()
}

/** A stationary twilight reflected on water. All the light from the sky
 * stays above the names. Only marks in the roster denote people. */
export function horizon(c: Pen, w: number, h: number) {
  const x = w * 0.55, line = h * 0.6
  const sky = (y: number, scale: number) => {
    c.save()
    c.translate(x, y)
    c.scale(w, h * scale)
    c.beginPath()
    c.rect(-0.55, -0.6, 1, 0.6)
    c.clip()
    glow(c, 0.05, 0, 0.5, 0.59, '#5661be')
    glow(c, 0.13, 0, 0.32, 0.42, '#ac83bd')
    glow(c, -0.16, 0, 0.32, 0.27, '#5697b4')
    glow(c, 0, 0, 0.26, 0.25, '#fd966c')
    glow(c, 0, 0, 0.125, 0.16, '#ffce90')
    glow(c, 0, 0, 0.07, 0.048, '#fff8d4')
    c.restore()
  }
  sky(line, 1)
  c.save()
  c.globalAlpha = 0.52
  sky(line, -0.64)
  c.restore()
  glow(c, x, line, w * 0.39, 1.5, '#ffdfbc')
  for (const [dx, depth, span] of [
    [0, 0.017, 0.064], [-0.018, 0.028, 0.044], [0.01, 0.043, 0.056], [-0.008, 0.066, 0.032],
    [0.004, 0.093, 0.043], [-0.014, 0.117, 0.022], [0.008, 0.143, 0.026],
  ] as const) {
    glow(c, x + w * dx, line + h * depth, w * span, 1.5, '#ffe3bead')
  }
}
