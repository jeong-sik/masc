// A gradient that comes again, as stripes or in tiles, as a drawing: React
// Native draws one only once. Of a pattern in an SVG, iOS leaves out where it is
// turned to, Android where it begins, and iOS every size that is a share. So
// stripes are the dashes of one wide line, and tiles begin where their view does.
import { createHash } from 'node:crypto'
import type { Hex } from '../../colour.ts'
import type { Area } from '../../eyes/layout.ts'
import { spelledOut } from '../grounds.ts'
import type { Paint, Size, Stop } from '../screen.ts'

type Room = Pick<Area, 'w' | 'h'>
type Slope = Extract<Paint, { is: 'linear' }>
type Stripes = Slope & Required<Pick<Slope, 'every'>>
type Tiles = Extract<Paint, { is: 'tiles' }> & { readonly of: Extract<Paint, { is: 'linear' | 'radial' }> }
export type Again = Stripes | Tiles
export const comesAgain = (paint: Paint): paint is Again => (paint.is === 'tiles' ? paint.of.is === 'linear' || paint.of.is === 'radial' : paint.is === 'linear' && paint.every !== undefined)
/** A drawing, and where its view begins in the room. */
export interface Drawn { readonly svg: string; readonly left: number; readonly top: number }

type Attributes = Readonly<Record<string, string | undefined>>
const short = (n: number) => String(Math.round(n * 1000) / 1000 || 0)
const all = (given: Attributes) => Object.entries(given).map(([name, value]) => (value === undefined ? '' : ` ${name}="${value}"`)).join('')
const seen = (colour: Hex): number => (colour.length > 7 ? parseInt(colour.slice(7), 16) / 255 : 1)
const inked = (what: string, colour: Hex): Attributes => ({ [what]: colour.slice(0, 7), [`${what}-opacity`]: seen(colour) < 1 ? short(seen(colour)) : undefined })
const stopOf = ({ at, colour }: Stop): string => `<stop offset="${short(at)}" stop-color="${colour.slice(0, 7)}"${seen(colour) < 1 ? ` stop-opacity="${short(seen(colour))}"` : ''}/>`
/** `defined` is what `shown` asks for. On the web, the drawings of a page share the names of their pieces. */
function drawnWith(shown: (id: string) => string, defined: (id: string) => string = () => ''): string {
  const id = createHash('sha256').update(defined('') + shown('')).digest('hex').slice(0, 6), defs = defined(id)
  return `<svg width="100%" height="100%">${defs && `<defs>${defs}</defs>`}${shown(id)}</svg>`
}

// -- Stripes --
interface Band { readonly from: number; readonly to: number; readonly colour: Hex }
/** Into so many are colours cut that run into each other. */
const STEPS = 12
const TINY = 1e-4
const channels = (colour: Hex): readonly number[] => [1, 3, 5, 7].map(at => (at < colour.length ? parseInt(colour.slice(at, at + 2), 16) : 255))
function between(a: Hex, b: Hex, part: number): Hex {
  const [from, to] = [channels(a), channels(b)], alpha = from[3]! + (to[3]! - from[3]!) * part
  // As a browser has it, what cannot be seen brings no colour of its own.
  const mixed = [0, 1, 2].map(n => (alpha ? (from[n]! * from[3]! * (1 - part) + to[n]! * to[3]! * part) / alpha : 0))
  return `#${[...mixed, alpha].map(n => Math.round(n).toString(16).padStart(2, '0')).join('')}`
}
/** One piece from its begin to its end, each band in one colour. */
function bandsOf(stops: readonly Stop[]): readonly Band[] {
  const [first, last] = [stops[0]!, stops.at(-1)!], bands: Band[] = [], put = (from: number, to: number, colour: Hex) => {
    const before = bands.at(-1)
    if (to - from <= TINY) return
    if (before?.colour === colour) bands[bands.length - 1] = { ...before, to }
    else bands.push({ from, to, colour })
  }
  put(0, first.at, first.colour)
  for (const [n, { at, colour }] of stops.slice(0, -1).entries()) {
    const next = stops[n + 1]!, step = (next.at - at) / STEPS
    if (colour === next.colour) put(at, next.at, colour)
    else for (let k = 0; k < STEPS; k++) put(at + k * step, at + (k + 1) * step, between(colour, next.colour, (k + 0.5) / STEPS))
  }
  put(last.at, 1, last.colour)
  return bands
}
/** `line` goes across all stripes, and is so wide that each of its dashes is one. A piece begins `begin` after the line does. */
function striped(stops: readonly Stop[], every: number, begin: number, line: Attributes, wide: number): string {
  const bands = bandsOf(stops), isFull = bands.every(({ colour }) => seen(colour) === 1)
  return bands.filter(({ colour }) => seen(colour) > 0).map(({ from, to, colour }) => {
    // Under the next one it goes on, or a thin line would show between the two.
    const long = ((isFull ? 1 : to) - from) * every, off = (((-begin - from * every) % every) + every) % every
    return `<line${all({ ...line, ...inked('stroke', colour), 'stroke-width': short(wide), ...(every - long <= TINY ? {} : { 'stroke-dasharray': `${short(long)} ${short(every - long)}`, 'stroke-dashoffset': off ? short(off) : undefined }) })}/>`
  }).join('')
}
/** On another phone the room can be larger than here by as much. */
const MORE = 500
/** Those that lie straight can be the grid of a chart, and begin at an edge as in a browser. */
const STRAIGHT: Readonly<Record<number, Attributes>> = { 0: { x1: '0', y1: '100%', x2: '0', y2: '0' }, 90: { x1: '0', y1: '0', x2: '100%', y2: '0' }, 180: { x1: '0', y1: '0', x2: '0', y2: '100%' }, 270: { x1: '100%', y1: '0', x2: '0', y2: '0' } }
function stripesOf({ angle, every, stops }: Stripes, { w, h }: Room): string {
  const whole = ((angle % 360) + 360) % 360, wide = 2 * (Math.hypot(w, h) + MORE), straight = STRAIGHT[whole]
  if (straight) return drawnWith(() => striped(stops, every, 0, straight, wide))
  const turn = (angle * Math.PI) / 180, [dx, dy] = [Math.sin(turn), -Math.cos(turn)], half = (Math.abs(w * dx) + Math.abs(h * dy)) / 2, before = half + Math.ceil(MORE / every) * every, after = half + MORE
  return drawnWith(() => striped(stops, every, 0, { x1: short(w / 2 - dx * before), y1: short(h / 2 - dy * before), x2: short(w / 2 + dx * after), y2: short(h / 2 + dy * after) }, wide))
}

// -- Tiles --
/** Stripes within a tile, each written as often as it comes there. What goes on beyond the end of the tile ends with it. */
function unrolled({ every, ...once }: Slope, { w, h }: Room): Slope {
  const turn = (once.angle * Math.PI) / 180, long = Math.abs(w * Math.sin(turn)) + Math.abs(h * Math.cos(turn))
  if (every === undefined || !long) return once
  const stops = Array.from({ length: Math.ceil(long / every) }, (_, n) => once.stops.map(({ at, colour }): Stop => ({ at: ((n + at) * every) / long, colour }))).flat(), out = stops.findIndex(({ at }) => at > 1), last = stops[out - 1], next = stops[out]
  return { ...once, stops: last && next ? [...stops.slice(0, out), { at: 1, colour: between(last.colour, next.colour, (1 - last.at) / (next.at - last.at)) }] : stops }
}
/** From one end of the piece to the other. One that lies straight goes with its size on other phones. */
function rampOf(paint: Tiles['of'], { w, h }: Room, id: string): string {
  const stops = spelledOut(paint.stops).map(stopOf).join('')
  if (paint.is === 'radial') {
    const { x, y, circle } = paint, across = Math.max(x, 1 - x) * w, down = Math.max(y, 1 - y) * h, far = Math.hypot(across, down), [rx, ry] = circle ? [far, far] : [across * Math.SQRT2, down * Math.SQRT2]
    return `<radialGradient id="g${id}" gradientUnits="userSpaceOnUse" cx="0" cy="0" r="1" gradientTransform="translate(${short(x * w)} ${short(y * h)}) scale(${short(rx)} ${short(ry)})">${stops}</radialGradient>`
  }
  const turn = (paint.angle * Math.PI) / 180, [dx, dy] = [Math.sin(turn), -Math.cos(turn)], long = Math.abs(w * dx) + Math.abs(h * dy), isStraight = Math.abs(dx * dy) < 1e-6
  const [x1, y1, x2, y2] = isStraight ? [dx < -0.5 ? 1 : 0, dy < -0.5 ? 1 : 0, dx > 0.5 ? 1 : 0, dy > 0.5 ? 1 : 0] : [(w - dx * long) / 2, (h - dy * long) / 2, (w + dx * long) / 2, (h + dy * long) / 2]
  return `<linearGradient id="g${id}"${all({ gradientUnits: isStraight ? undefined : 'userSpaceOnUse', x1: short(x1), y1: short(y1), x2: short(x2), y2: short(y2) })}>${stops}</linearGradient>`
}
/** How tiles lie along one side of the room. `share` is how much of it one takes, where its size is no other. */
interface Side { readonly begin: number; readonly px: number; readonly share: number | undefined; readonly again: boolean }
function sideOf(size: Size | undefined, room: number, begin: number, again: boolean): Side {
  const share = size?.is === 'fixed' ? undefined : size?.is === 'part' ? size.of : 1
  return { begin, px: size?.is === 'fixed' ? size.px : share! * room, share, again }
}
const longOf = ({ px, share }: Side): string => (share === undefined ? short(px) : `${short(share * 100)}%`)
/** From end to end where they come again, and else only where the one is. */
const areaOf = (side: Side) => (side.again ? { at: undefined, long: '100%' } : { at: side.begin ? short(side.begin) : undefined, long: longOf(side) })
/** `at` is how large the box came out. */
export function drawnAgain(paint: Again, at: Room = { w: 0, h: 0 }): Drawn {
  if (paint.is === 'linear') return { svg: stripesOf(paint, at), left: 0, top: 0 }
  const wide = sideOf(paint.size?.width, at.w, paint.x, paint.across), high = sideOf(paint.size?.height, at.h, paint.y, paint.down), of = paint.of.is === 'linear' ? unrolled(paint.of, { w: wide.px, h: high.px }) : paint.of
  const whole = of.is === 'linear' ? ((of.angle % 360) + 360) % 360 : undefined, isAcross = whole === 90 || whole === 270, ramp = (id: string) => rampOf(of, { w: wide.px, h: high.px }, id)
  if (whole === undefined || STRAIGHT[whole] === undefined) {
    // The first one begins at the edge of the view, which stands out of the room by what is left of it.
    const firstOf = ({ begin, px, again }: Side) => (again ? (((begin % px) + px) % px ? (((begin % px) + px) % px) - px : 0) : begin), piece = { width: short(wide.px), height: short(high.px) }
    const area = { width: wide.again ? '100%' : piece.width, height: high.again ? '100%' : piece.height }
    return { svg: drawnWith(id => `<rect${all(area)} fill="url(#p${id})"/>`, id => `${ramp(id)}<pattern id="p${id}" patternUnits="userSpaceOnUse"${all(piece)}><rect${all(piece)} fill="url(#g${id})"/></pattern>`), left: firstOf(wide), top: firstOf(high) }
  }
  // Its colours change along one side only. Along the other one, one is as good as many.
  const [main, other] = isAcross ? [wide, high] : [high, wide], [x, y] = [areaOf(wide), areaOf(high)], area = { x: x.at, y: y.at, width: x.long, height: y.long }, filled = (one: Attributes) => (id: string) => `<rect${all(one)} fill="url(#g${id})"/>`
  if (!main.again) return { svg: drawnWith(filled(area), ramp), left: 0, top: 0 }
  if (main.share !== undefined) {
    const { share, begin } = main, tiles = Array.from({ length: Math.ceil(1 / share) + (begin ? 1 : 0) }, (_, n) => filled({ ...area, [isAcross ? 'x' : 'y']: `${short((begin > 0 ? n - 1 : n) * share * 100)}%`, [isAcross ? 'width' : 'height']: longOf(main) }))
    const shown = (id: string) => tiles.map(tile => tile(id)).join('')
    return { svg: drawnWith(id => (begin ? `<g transform="translate(${isAcross ? short(begin) : 0} ${isAcross ? 0 : short(begin)})">${shown(id)}</g>` : shown(id)), ramp), left: 0, top: 0 }
  }
  const middle = other.again ? '0' : short(other.begin + other.px / 2), line = isAcross ? { x1: '0', y1: middle, x2: '100%', y2: middle } : { x1: middle, y1: '0', x2: middle, y2: '100%' }
  const stops = (whole === 0 || whole === 270 ? of.stops.toReversed().map(stop => ({ ...stop, at: 1 - stop.at })) : of.stops)
  return { svg: drawnWith(() => striped(stops, main.px, main.begin, line, other.again ? 2 * (Math.max(at.w, at.h) + MORE) : other.px)), left: 0, top: 0 }
}
