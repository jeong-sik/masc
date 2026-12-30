// A gradient that comes again, as stripes or in tiles, as a drawing: React
// Native draws one only once.
import { createHash } from 'node:crypto'
import type { Area } from '../../eyes/layout.ts'
import type { Paint, Size, Stop } from '../screen.ts'

type Room = Pick<Area, 'w' | 'h'>
type Slope = Extract<Paint, { is: 'linear' }>
type Tiles = Extract<Paint, { is: 'tiles' }> & { readonly of: Extract<Paint, { is: 'linear' | 'radial' }> }
export type Again = (Slope & Required<Pick<Slope, 'every'>>) | Tiles
export const comesAgain = (paint: Paint): paint is Again => (paint.is === 'tiles' ? paint.of.is === 'linear' || paint.of.is === 'radial' : paint.is === 'linear' && paint.every !== undefined)

const short = (n: number) => String(Math.round(n * 1000) / 1000 || 0)
const stopOf = ({ at, colour }: Stop): string => `<stop offset="${short(at)}" stop-color="${colour.slice(0, 7)}"${colour.length > 7 ? ` stop-opacity="${short(parseInt(colour.slice(7), 16) / 255)}"` : ''}/>`
const all = (given: Readonly<Record<string, string | undefined>>) => Object.entries(given).map(([name, value]) => (value === undefined ? '' : ` ${name}="${value}"`)).join('')
/** `inside` is one piece of it, and `ramps` the colours that it asks for. On the web, the drawings of a page share the names of their pieces. */
function repeated(ramps: (id: string) => string, given: Readonly<Record<string, string | undefined>>, inside: (id: string) => string): string {
  const id = createHash('sha256').update(ramps('') + all(given) + inside('')).digest('hex').slice(0, 6)
  return `<svg width="100%" height="100%"><defs>${ramps(id)}<pattern id="p${id}" patternUnits="userSpaceOnUse"${all(given)}>${inside(id)}</pattern></defs><rect width="100%" height="100%" fill="url(#p${id})"/></svg>`
}

/** Where one piece ends and the next begins a thin line can show, so a piece is longer than most boxes. */
const LONG = 1000
/** Lines that lie straight can be the grid of a chart, and begin where those of the browser did. Where slanted ones begin nobody sees. */
function beginOf(angle: number, every: number, at: Room): number {
  const back = angle % 360 === 0 ? at.h : angle % 360 === 270 ? at.w : 0
  return back ? every - (back % every) : 0
}
function stripesOf({ angle, every, stops }: Slope & Required<Pick<Slope, 'every'>>, at: Room): string {
  const begin = beginOf(angle, every, at), x = begin ? short(begin) : undefined, size = { width: short(every), height: String(LONG) }
  return repeated(id => `<linearGradient id="g${id}">${stops.map(stopOf).join('')}</linearGradient>`, { x, ...size, patternTransform: `rotate(${short(angle - 90)})` }, id => `<rect${all({ x, ...size })} fill="url(#g${id})"/>`)
}

/** From one end of the piece to the other. One that lies straight goes with its size on other phones. */
function rampOf(paint: Tiles['of'], { w, h }: Room, id: string): string {
  const stops = paint.stops.map(stopOf).join('')
  if (paint.is === 'radial') {
    const { x, y, circle } = paint, across = Math.max(x, 1 - x) * w, down = Math.max(y, 1 - y) * h, far = Math.hypot(across, down), [rx, ry] = circle ? [far, far] : [across * Math.SQRT2, down * Math.SQRT2]
    return `<radialGradient id="g${id}" gradientUnits="userSpaceOnUse" cx="0" cy="0" r="1" gradientTransform="translate(${short(x * w)} ${short(y * h)}) scale(${short(rx)} ${short(ry)})">${stops}</radialGradient>`
  }
  const turn = (paint.angle * Math.PI) / 180, [dx, dy] = [Math.sin(turn), -Math.cos(turn)], long = Math.abs(w * dx) + Math.abs(h * dy), isStraight = Math.abs(dx * dy) < 1e-6
  const [x1, y1, x2, y2] = isStraight ? [dx < -0.5 ? 1 : 0, dy < -0.5 ? 1 : 0, dx > 0.5 ? 1 : 0, dy > 0.5 ? 1 : 0] : [(w - dx * long) / 2, (h - dy * long) / 2, (w + dx * long) / 2, (h + dy * long) / 2]
  return `<linearGradient id="g${id}"${all({ gradientUnits: isStraight ? undefined : 'userSpaceOnUse', x1: short(x1), y1: short(y1), x2: short(x2), y2: short(y2) })}>${stops}</linearGradient>`
}
const inPx = (size: Size | undefined, side: number): number => (size?.is === 'fixed' ? size.px : size?.is === 'part' ? size.of * side : side)
const told = (size: Size | undefined): string => (size?.is === 'fixed' ? short(size.px) : `${short(size?.is === 'part' ? size.of * 100 : 100)}%`)
/** `at` is how large the box came out. */
export function drawnAgain(paint: Again, at: Room = { w: 0, h: 0 }): string {
  if (paint.is === 'linear') return stripesOf(paint, at)
  const { of, size, x, y, across, down } = paint, piece = { width: told(size?.width), height: told(size?.height) }
  // Where it goes only one way, the next one to the other side is as far away as the room is large.
  return repeated(id => rampOf(of, { w: inPx(size?.width, at.w), h: inPx(size?.height, at.h) }, id), { x: x ? short(x) : undefined, y: y ? short(y) : undefined, width: across ? piece.width : '100%', height: down ? piece.height : '100%' }, id => `<rect${all(piece)} fill="url(#g${id})"/>`)
}
