/** Canvases nobody sees, to draw something once and show it many times. */

export interface Sheet {
  readonly canvas: OffscreenCanvas
  readonly context: OffscreenCanvasRenderingContext2D
  /** Pixels of the canvas in one CSS pixel. The context draws in CSS pixels. */
  readonly scale: number
}

export function sheet(w: number, h: number, scale = 1): Sheet {
  const canvas = new OffscreenCanvas(Math.max(1, Math.round(w * scale)), Math.max(1, Math.round(h * scale))), context = canvas.getContext('2d')
  if (context === null) throw new Error('no 2d context')
  context.scale(scale, scale)
  return { canvas, context, scale }
}
