// A gradient that comes again, such as stripes, as a drawing: React Native
// draws one only once.
import { createHash } from 'node:crypto'
import type { Area } from '../../eyes/layout.ts'
import type { Paint, Stop } from '../screen.ts'

type Slope = Extract<Paint, { is: 'linear' }>
export type Stripes = Slope & Required<Pick<Slope, 'every'>>
export const isStriped = (paint: Paint): paint is Stripes => paint.is === 'linear' && paint.every !== undefined

/** Where one piece ends and the next begins a thin line can show, so a piece is longer than most boxes. */
const LONG = 1000
const short = (n: number) => String(Math.round(n * 1000) / 1000)
const stopOf = ({ at, colour }: Stop): string => `<stop offset="${short(at)}" stop-color="${colour.slice(0, 7)}"${colour.length > 7 ? ` stop-opacity="${short(parseInt(colour.slice(7), 16) / 255)}"` : ''}/>`

/** Lines that lie straight can be the grid of a chart, and begin where those of the browser did. Where slanted ones begin nobody sees. */
function beginOf({ angle, every }: Stripes, at: Pick<Area, 'w' | 'h'>): number {
  const back = angle % 360 === 0 ? at.h : angle % 360 === 270 ? at.w : 0
  return back ? every - (back % every) : 0
}
/** One piece of it is laid beside itself over whatever room there is. `at` is how large the box came out. */
export function stripesOf(paint: Stripes, at: Pick<Area, 'w' | 'h'> = { w: 0, h: 0 }): string {
  const { angle, every, stops } = paint, begin = short(beginOf(paint, at))
  const size = `width="${short(every)}" height="${LONG}"`, ramp = stops.map(stopOf).join(''), turned = `${begin === '0' ? '' : `x="${begin}" `}patternTransform="rotate(${short(angle - 90)})"`
  // On the web, the drawings of a page share the names of their pieces.
  const id = createHash('sha256').update(size + turned + ramp).digest('hex').slice(0, 6)
  return `<svg width="100%" height="100%"><defs><linearGradient id="g${id}">${ramp}</linearGradient><pattern id="p${id}" patternUnits="userSpaceOnUse" ${size} ${turned}><rect ${begin === '0' ? '' : `x="${begin}" `}${size} fill="url(#g${id})"/></pattern></defs><rect width="100%" height="100%" fill="url(#p${id})"/></svg>`
}
