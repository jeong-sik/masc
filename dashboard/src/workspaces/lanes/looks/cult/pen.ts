/** Flat shapes with a thick ink line, from SVG path strings, in the colours of the place a candle stands in. */

import { INK } from './tints'

export const round = (v: number): number => Math.round(v * 1e4) / 1e4

export interface Pen {
  /** A shape filled and outlined in ink. `line` 0 leaves the outline away. */
  readonly shape: (d: string, fill: string, line?: number) => void
  readonly stroke: (d: string, colour: string, width: number) => void
  /** Everything `draw` makes stays inside `d`. */
  readonly inside: (d: string, draw: () => void) => void
  readonly turned: (x: number, y: number, degrees: number, draw: () => void) => void
}

export function penOn(context: OffscreenCanvasRenderingContext2D, tone: (colour: string) => string): Pen {
  context.lineJoin = 'round'
  context.lineCap = 'round'
  const stroke = (path: Path2D, colour: string, width: number) => {
    context.strokeStyle = tone(colour)
    context.lineWidth = width
    context.stroke(path)
  }
  const kept = (draw: () => void) => { context.save(); draw(); context.restore() }
  return {
    shape(d, fill, line = 0) {
      const path = new Path2D(d)
      context.fillStyle = tone(fill)
      context.fill(path)
      if (line > 0) stroke(path, INK, line)
    },
    stroke: (d, colour, width) => { stroke(new Path2D(d), colour, width) },
    inside: (d, draw) => { kept(() => { context.clip(new Path2D(d)); draw() }) },
    turned: (x, y, degrees, draw) => { kept(() => { context.translate(x, y); context.rotate(degrees * Math.PI / 180); draw() }) },
  }
}

export const oval = (x: number, y: number, rx: number, ry = rx): string =>
  `M${round(x - rx)} ${round(y)}A${round(rx)} ${round(ry)} 0 1 1 ${round(x + rx)} ${round(y)}A${round(rx)} ${round(ry)} 0 1 1 ${round(x - rx)} ${round(y)}Z`

/** A path of absolute M, L, Q, C and Z whose places are written in units of `u`, around (`x`, `y`). */
export const at = (x: number, y: number, u: number, d: string): string => {
  let first = true
  return d.replace(/-?\d*\.?\d+/g, (part) => {
    const v = round((first ? x : y) + Number(part) * u)
    first = !first
    return ` ${v}`
  })
}

export const box = (x: number, y: number, w: number, h: number, r: number): string =>
  `M${round(x + r)} ${round(y)}H${round(x + w - r)}Q${round(x + w)} ${round(y)} ${round(x + w)} ${round(y + r)}V${round(y + h - r)}Q${round(x + w)} ${round(y + h)} ${round(x + w - r)} ${round(y + h)}H${round(x + r)}Q${round(x)} ${round(y + h)} ${round(x)} ${round(y + h - r)}V${round(y + r)}Q${round(x)} ${round(y)} ${round(x + r)} ${round(y)}Z`
