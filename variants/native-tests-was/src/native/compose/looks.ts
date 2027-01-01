// What something wears, as links of a modifier. The first of them is outside:
// what falls from it, then its ground, then its edges, then what it holds.
import type { Area } from '../../eyes/layout.ts'
import { call, fine, number, thousandth } from '../code.ts'
import type { Corners, Edge, Edges, Fit, Look, Paint, Shade, Size } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { dp, type Links } from './code.ts'
import type { Ink } from './theme.ts'

/** `picture` is what paints that file. */
export interface Paints { readonly ink: Ink; readonly picture: (file: string) => string }

const PLAIN = 'RectangleShape'
export function shapeOf(corners: Corners, at: Pick<Area, 'w' | 'h'> | undefined): string {
  const [a, b, c, d] = corners
  if (!a && !b && !c && !d) return PLAIN
  if (a !== b || b !== c || c !== d) return call('RoundedCornerShape', [a > 0 && `topStart = ${dp(a)}`, b > 0 && `topEnd = ${dp(b)}`, c > 0 && `bottomEnd = ${dp(c)}`, d > 0 && `bottomStart = ${dp(d)}`])
  // Two round ends stay round where it comes out larger.
  return at && a >= Math.min(at.w, at.h) / 2 - 0.5 ? 'CircleShape' : `RoundedCornerShape(${dp(a)})`
}

export const scaleOf = (fit: Fit): string => ({ cover: 'ContentScale.Crop', contain: 'ContentScale.Fit', fill: 'ContentScale.FillBounds', none: 'ContentScale.None' })[fit]
/** A gradient, or one colour, to paint with. */
function brushOf(paint: Exclude<Paint, { is: 'picture' | 'tiles' }>, ink: Ink): string {
  if (paint.is === 'colour') return `SolidColor(${ink(paint.colour)})`
  const stops = paint.stops.map(s => `${thousandth(s.at)}f to ${ink(s.colour)}`)
  return paint.is === 'linear' ? call('slope', [`${number(paint.angle)}f`, ...stops, paint.every !== undefined && `every = ${dp(paint.every)}`]) : call('glow', [`${thousandth(paint.x)}f`, `${thousandth(paint.y)}f`, ...stops, paint.circle && 'circle = true'])
}
const farOf = (name: 'width' | 'height', size: Size): string => (size.is === 'fixed' ? `${name} = ${dp(size.px)}` : `${name === 'width' ? 'wide' : 'high'} = ${size.is === 'part' ? fine(size.of) : 1}f`)
function groundOf(paint: Paint, paints: Paints, shape: string): string {
  const { ink, picture } = paints, inside = shape !== PLAIN && shape
  if (paint.is === 'colour') return `.${call('background', [ink(paint.colour), inside])}`
  if (paint.is === 'picture') return `.${call('ground', [picture(paint.picture), scaleOf(paint.fit), inside])}`
  if (paint.is !== 'tiles') return `.${call('background', [brushOf(paint, ink), inside])}`
  const { of, size, x, y, across, down } = paint
  if (of.is === 'tiles' || (!size && of.is !== 'picture')) return groundOf(of, paints, shape)
  return `.${call('tiles', [of.is === 'picture' ? picture(of.picture) : brushOf(of, ink), ...(size ? [farOf('width', size.width), farOf('height', size.height)] : []), x !== 0 && `x = ${dp(x)}`, y !== 0 && `y = ${dp(y)}`, !across && 'across = false', !down && 'down = false', inside && `shape = ${inside}`])}`
}
const shadeOf = ({ x, y, blur, spread, colour }: Shade, ink: Ink): string => call('shade', [ink(colour), dp(blur), x !== 0 && `x = ${dp(x)}`, y !== 0 && `y = ${dp(y)}`, spread !== 0 && `spread = ${dp(spread)}`])
const isSame = (one: Edge, other: Edge): boolean => one.width === other.width && one.colour === other.colour && one.dashed === other.dashed
const SIDES = { top: 'Side.Top', right: 'Side.Right', bottom: 'Side.Bottom', left: 'Side.Left' } as const
function edgesOf(edges: Edges, ink: Ink, shape: string, isCovered: boolean): Links {
  const sides = Object.entries(edges) as readonly (readonly [keyof typeof SIDES, Edge])[], first = sides[0]?.[1]
  if (first && sides.length === 4 && sides.every(([, one]) => isSame(one, first))) return [`.${call(first.dashed || isCovered ? 'line' : 'border', [dp(first.width), ink(first.colour), shape !== PLAIN && shape, first.dashed && 'dashed = true'])}`]
  // A straight line would stand out of a round corner.
  const bent = shape === PLAIN ? [] : sides.filter(([, one]) => !one.dashed)
  return [
    ...(bent.length ? [`.${call('edges', [shape, ...bent.map(([side, one]) => `${side} = ${dp(one.width)} to ${ink(one.colour)}`)])}`] : []),
    ...sides.flatMap(([side, one]) => (shape === PLAIN || one.dashed ? [`.${call('edge', [SIDES[side], dp(one.width), ink(one.colour), one.dashed && 'dashed = true'])}`] : [])),
  ]
}

/** `taps` is one that somebody presses, and what shows that ends at its round edge. On one that is `covered` something can stand over its border, which Compose would draw above that. */
export function linksOf(look: Look, at: Area | undefined, paints: Paints, { taps, covered }: { readonly taps: boolean; readonly covered: boolean }, miss: Miss): Links {
  const { ink } = paints, { ground, edges, corners, shades, opacity, cuts, turn } = look, shape = shapeOf(corners, at), outer = shades.filter(s => !s.inside), links: string[] = []
  if (turn) {
    const { degrees, scale, x, y, about } = turn, isMoved = degrees === 0 && scale === 1
    links.push(isMoved ? `.${call('offset', [x !== 0 && `x = ${dp(x)}`, y !== 0 && `y = ${dp(y)}`])}` : `.${call('turned', [degrees !== 0 && `degrees = ${number(degrees)}f`, scale !== 1 && `scale = ${thousandth(scale)}f`, x !== 0 && `x = ${dp(x)}`, y !== 0 && `y = ${dp(y)}`, (about.x !== 0.5 || about.y !== 0.5) && `about = TransformOrigin(${thousandth(about.x)}f, ${thousandth(about.y)}f)`])}`)
  }
  // Android draws something that is half seen into a room of its own size, where nothing falls beyond its edges.
  if (opacity < 1) links.push(outer.length ? `.graphicsLayer { alpha = ${thousandth(opacity)}f; compositingStrategy = CompositingStrategy.ModulateAlpha }` : `.alpha(${thousandth(opacity)}f)`)
  if (outer.length && !ground.length) miss('a shadow of something without a ground', 'Android draws it also behind the thing itself, where it shows through.', 'approximated')
  for (const one of outer.toReversed()) links.push(`.dropShadow(${shape}, ${shadeOf(one, ink)})`)
  const isCut = cuts || (taps && shape !== PLAIN)
  if (isCut) links.push(`.clip(${shape})`)
  // The last of a list lies under the others. What is cut already needs no shape of its own.
  for (const one of ground.toReversed()) links.push(groundOf(one, paints, isCut ? PLAIN : shape))
  for (const one of shades.filter(s => s.inside).toReversed()) links.push(`.innerShadow(${shape}, ${shadeOf(one, ink)})`)
  return [...links, ...edgesOf(edges, ink, shape, covered)]
}
