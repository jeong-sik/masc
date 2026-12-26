import { disk } from '../kit/canvas-words'
import { paper } from '../kit/ambient-colours'

/** Washes fade into the paper within the bounds of the illustration. The sun
 * remains round regardless of the aspect ratio of the landscape. */
export function hills(c: CanvasRenderingContext2D, w: number, h: number) {
  const x = w * 0.59, y = h * 0.39
  const wash = c.createRadialGradient(x, y, 0, x, y, h * 0.68)
  wash.addColorStop(0, '#f3ba89a1')
  wash.addColorStop(1, '#f3ba8900')
  disk(c, x, y, h * 0.68, wash)
  const sun = c.createLinearGradient(x, y - h * 0.12, x, y + h * 0.12)
  sun.addColorStop(0, '#dc7959')
  sun.addColorStop(1, '#efaf76')
  disk(c, x, y, h * 0.12, sun)

  c.scale(w, h)
  function ridge(path: Path2D, colour: string, from: number, to: number) {
    const fog = c.createLinearGradient(0, from, 0, to)
    fog.addColorStop(0, colour)
    fog.addColorStop(1, paper.ground)
    c.fillStyle = fog
    c.fill(path)
  }
  const far = new Path2D()
  far.moveTo(0, 0.76)
  far.bezierCurveTo(0.16, 0.61, 0.19, 0.58, 0.31, 0.47)
  far.bezierCurveTo(0.37, 0.42, 0.39, 0.59, 0.48, 0.56)
  far.bezierCurveTo(0.6, 0.52, 0.63, 0.68, 0.75, 0.51)
  far.bezierCurveTo(0.84, 0.37, 0.89, 0.51, 1, 0.23)
  far.lineTo(1, 1)
  far.lineTo(0, 1)
  ridge(far, '#b2c7ba', 0.36, 0.78)

  const middle = new Path2D()
  middle.moveTo(0, 0.62)
  middle.bezierCurveTo(0.13, 0.64, 0.24, 0.54, 0.33, 0.63)
  middle.bezierCurveTo(0.39, 0.72, 0.49, 0.71, 0.64, 0.81)
  middle.lineTo(0, 1)
  ridge(middle, '#729587', 0.56, 0.84)

  const near = new Path2D()
  near.moveTo(0.16, 1)
  near.bezierCurveTo(0.49, 0.84, 0.61, 0.77, 0.72, 0.67)
  near.bezierCurveTo(0.84, 0.56, 0.89, 0.6, 1, 0.46)
  near.lineTo(1, 1)
  near.closePath()
  ridge(near, '#365e57', 0.46, 0.98)
  const edge = c.createLinearGradient(0, 0, 0.32, 0)
  edge.addColorStop(0, paper.ground)
  edge.addColorStop(1, paper.ground + '00')
  c.fillStyle = edge
  c.fillRect(0, 0, 0.32, 1)
}
