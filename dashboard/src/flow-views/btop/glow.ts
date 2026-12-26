/** A canvas whose marks shine: light spreads under them, so that each keeps its own colour. */

import { sheet, type Sheet } from '../kit/sheets'

export interface Shining {
  readonly canvas: HTMLCanvasElement
  readonly resize: (w: number, h: number, scale: number) => void
  /** Empties it and lets `draw` put marks on it, in CSS pixels. `spreads` are how often the light is halved, with its strength. */
  readonly paint: (draw: (marks: OffscreenCanvasRenderingContext2D) => void, spreads: readonly (readonly [halvings: number, strength: number])[], after?: (page: CanvasRenderingContext2D) => void) => void
}

export function shining(className: string): Shining {
  const canvas = document.createElement('canvas'), context = canvas.getContext('2d')
  if (context === null) throw new Error('no 2d context')
  canvas.className = className
  let w = 1, h = 1, marks: Sheet = sheet(1, 1), down: Sheet[] = [], up: Sheet[] = []

  /** Halved again and again and doubled back: a wide soft light, in every browser, for the price of a few small pictures. */
  const soften = (halvings: number): OffscreenCanvas => {
    let last = down[halvings - 1]?.canvas ?? marks.canvas
    for (let i = halvings - 2; i >= 0; i--) {
      const to = up[i]
      if (to === undefined) break
      to.context.clearRect(0, 0, w, h)
      to.context.drawImage(last, 0, 0, w, h)
      last = to.canvas
    }
    return last
  }

  return {
    canvas,
    resize(width, height, scale) {
      w = width; h = height
      canvas.width = Math.round(w * scale); canvas.height = Math.round(h * scale)
      canvas.style.width = `${w}px`; canvas.style.height = `${h}px`
      marks = sheet(w, h, scale)
      const halves = () => Array.from({ length: 5 }, (_, i) => { const made = sheet(w, h, 1 / 2 ** (i + 1)); made.context.imageSmoothingQuality = 'high'; return made })
      down = halves(); up = halves()
      context.setTransform(scale, 0, 0, scale, 0, 0)
      context.imageSmoothingQuality = 'high'
    },
    paint(draw, spreads, after) {
      marks.context.clearRect(0, 0, w, h)
      marks.context.save()
      draw(marks.context)
      marks.context.restore()
      let from = marks.canvas
      for (const half of down) {
        half.context.clearRect(0, 0, w, h)
        half.context.drawImage(from, 0, 0, w, h)
        from = half.canvas
      }
      context.clearRect(0, 0, w, h)
      context.globalCompositeOperation = 'lighter'
      for (const [halvings, strength] of spreads) { context.globalAlpha = strength; context.drawImage(soften(halvings), 0, 0, w, h) }
      context.globalAlpha = 1
      context.globalCompositeOperation = 'source-over'
      context.drawImage(marks.canvas, 0, 0, w, h)
      after?.(context)
    },
  }
}
