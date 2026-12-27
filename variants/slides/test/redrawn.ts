// Shapes of a slide as a drawing, by the rules that DrawingML has for them, so
// that a browser can show what a file says beside the page that it came from.
import { type Area, pointsOf } from '../src/carry/slides/areas.ts'
import type { Fill } from '../src/carry/slides/fills.ts'
import type { Shape } from '../src/carry/slides/shapes.ts'
import type { Paint } from '../src/carry/slides/theme.ts'
import type { Region } from '../src/eyes/look.ts'
import type { Pixels } from '../src/eyes/png.ts'

const outline = ({ box: { x, y, width, height }, ...area }: Area) => (width && height ? `M${pointsOf({ box: { x, y, width, height }, ...area }).map(point => point.join()).join('L')}Z` : `M${x},${y}L${x + width},${y + height}`)
const painted = (as: 'fill' | 'stroke', { colour, alpha }: Paint) => `${as}="#${colour}" ${as}-opacity="${alpha}"`

/** All of them on one sheet. The dashes of a line are left out, since each program begins them elsewhere. */
export function redrawn(ground: Fill, shapes: readonly Shape[], sheet: Region): string {
  const defined: string[] = []
  /** The line of a gradient goes through the middle of its box, and is as long as that is in its direction. */
  const filled = (fill: Fill, { x, y, width, height }: Region): string => {
    if (fill.kind === 'plain') return painted('fill', fill.paint)
    const angle = (fill.turn * Math.PI) / 180, [across, down] = [Math.cos(angle), Math.sin(angle)], half = (Math.abs(across) * width + Math.abs(down) * height) / 2, at = (way: number) => [x + width / 2 + way * half * across, y + height / 2 + way * half * down] as const, [from, to] = [at(-1), at(1)]
    defined.push(`<linearGradient id="g${defined.length}" gradientUnits="userSpaceOnUse" x1="${from[0]}" y1="${from[1]}" x2="${to[0]}" y2="${to[1]}">${fill.stops.map(({ at, paint }) => `<stop offset="${at}" stop-color="#${paint.colour}" stop-opacity="${paint.alpha}"/>`).join('')}</linearGradient>`)
    return `fill="url(#g${defined.length - 1})"`
  }
  const drawn = shapes.map(({ area, hole, way, fill, line, shade }) => {
    const { x, y, width, height } = area.box, path = `d="${outline(area)}${hole ? outline(hole) : ''}" fill-rule="evenodd"`, stroke = line ? `stroke-width="${line.width}"` : ''
    const share = (long: number) => 1 + (2 * (shade?.grown ?? 0)) / long, middle = [x + width / 2, y + height / 2]
    // The blur of a shadow in CSS is twice the deviation that a filter is told: https://www.w3.org/TR/css-backgrounds-3/#shadow-blur.
    const thrown = shade ? `<g style="filter:blur(${shade.blur / 2}px)"><path transform="translate(${shade.right} ${shade.down}) translate(${middle.join(' ')}) scale(${share(width)} ${share(height)}) translate(${middle.map(n => -n).join(' ')})" ${path} ${painted('fill', shade.paint)} ${line ? `${stroke} ${painted('stroke', shade.paint)}` : ''}/></g>` : ''
    return `<g transform="matrix(${way.join(' ')})">${thrown}<path ${path} ${fill ? filled(fill, area.box) : 'fill="none"'} ${line ? `${stroke} ${painted('stroke', line.paint)}` : ''}/></g>`
  })
  const below = `<rect width="${sheet.width}" height="${sheet.height}" ${filled(ground, sheet)}/>`
  return `<style>body{margin:0;background:#fff} svg{display:block}</style><svg width="${sheet.width}" height="${sheet.height}" stroke-miterlimit="8"><defs>${defined.join('')}</defs>${below}${drawn.join('')}</svg>`
}

/** How far the colours at a point of the one picture are from all that the other has at and around that point, so that an edge may lie between two points. */
function beyond(one: Pixels, other: Pixels, x: number, y: number): number {
  let most = 0
  for (let c = 0; c < 3; c++) {
    const own = one.data[(y * one.width + x) * one.channels + c] ?? 0
    let low = 255, high = 0
    for (let v = Math.max(0, y - 1); v <= Math.min(other.height - 1, y + 1); v++) for (let u = Math.max(0, x - 1); u <= Math.min(other.width - 1, x + 1); u++) { const n = other.data[(v * other.width + u) * other.channels + c] ?? 0; low = Math.min(low, n); high = Math.max(high, n) }
    most = Math.max(most, own - high, low - own)
  }
  return most
}
/** The point of a place where two pictures are furthest apart, by a colour from 0 to 255. */
export function furthest(one: Pixels, other: Pixels, { x: left, y: top, width, height }: Region): { readonly by: number; readonly x: number; readonly y: number } {
  let worst = { by: 0, x: left, y: top }
  for (let y = top; y < top + height; y++) for (let x = left; x < left + width; x++) { const by = Math.max(beyond(one, other, x, y), beyond(other, one, x, y)); if (by > worst.by) worst = { by, x, y } }
  return worst
}
