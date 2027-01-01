// What something wears, as the decorations of a Container. One BoxDecoration has
// a colour or a gradient, a picture on that, and lines around it. What is more
// than that, or what Flutter does not draw by itself, comes in Layers.
import type { Hex } from '../../colour.ts'
import type { Area } from '../../eyes/layout.ts'
import { number, thousandth } from '../code.ts'
import { lying } from '../drawings.ts'
import type { Corners, Edge, Edges, Fit, Look, Paint, Shade, Sides, Size, Stop } from '../screen.ts'
import { NOWHERE } from '../screen.ts'
import type { Miss } from '../styles.ts'
import { type Dart, listed, made, px } from './code.ts'
import type { Ink } from './theme.ts'

/** `picture` is that file as Flutter reads it. It reads no SVG: one of those has its text in `svgs`, and is a `drawing`. */
export interface Paints { readonly ink: Ink; readonly picture: (file: string) => Dart; readonly drawing: (file: string) => Dart; readonly svgs: ReadonlyMap<string, string> }
export const fitOf = (fit: Fit): Dart => `BoxFit.${fit}`
/** An SVG that fills a room of another shape still says itself how it lies there. */
export const drawnFit = (svg: string, fit: Fit): Fit => (fit === 'fill' ? lying(svg).fit : fit)

// -- Shapes --
const round = (r: number): Dart => made('Radius.circular', {}, [px(r)])
/** Two round ends stay round where it comes out larger. */
const FULL = 999
const isFull = ([a, b, c, d]: Corners, at: Pick<Area, 'w' | 'h'> | undefined): boolean => a > 0 && a === b && b === c && c === d && at !== undefined && a >= Math.min(at.w, at.h) / 2 - 0.5
function radiiOf(corners: Corners, at: Pick<Area, 'w' | 'h'> | undefined): Dart | undefined {
  const [a, b, c, d] = corners
  if (!a && !b && !c && !d) return undefined
  if (a === b && b === c && c === d) return made('BorderRadius.all', {}, [round(isFull(corners, at) ? FULL : a)])
  if (a === b && c === d) return made('BorderRadius.vertical', { top: a > 0 && round(a), bottom: c > 0 && round(c) })
  if (a === d && b === c) return made('BorderRadius.horizontal', { left: a > 0 && round(a), right: b > 0 && round(b) })
  return made('BorderRadius.only', { topLeft: a > 0 && round(a), topRight: b > 0 && round(b), bottomLeft: d > 0 && round(d), bottomRight: c > 0 && round(c) })
}
const isCircle = (corners: Corners, at: Pick<Area, 'w' | 'h'> | undefined, isFixed: boolean): boolean => isFixed && at !== undefined && Math.abs(at.w - at.h) < 0.5 && corners.every(r => r >= at.w / 2 - 0.5)

// -- Colours --
const CLEAR = /^#[\da-f]{6}00$/
/** A browser mixes a clear colour as if it had none, and Flutter goes through its red, green and blue. So it has those of its neighbours. */
const cleared = (stops: readonly Stop[]): readonly Stop[] => stops.flatMap((stop, i): readonly Stop[] => {
  if (!CLEAR.test(stop.colour)) return [stop]
  const beside = [stops[i - 1], stops[i + 1]].flatMap((one): readonly Hex[] => (one && !CLEAR.test(one.colour) ? [`#${one.colour.slice(1, 7)}00`] : []))
  return beside.length ? [...new Set(beside)].map(colour => ({ ...stop, colour })) : [stop]
})
const TOWARDS: Readonly<Record<number, readonly [begin: string, end: string]>> = { 0: ['bottomCenter', 'topCenter'], 90: ['centerLeft', 'centerRight'], 180: ['topCenter', 'bottomCenter'], 270: ['centerRight', 'centerLeft'] }
function gradientOf(paint: Extract<Paint, { is: 'linear' | 'radial' }>, ink: Ink): Dart {
  const all = cleared(paint.stops), [first, last, more] = all, given = { colors: listed(all.map(s => ink(s.colour))), stops: listed(all.map(s => thousandth(s.at))) }
  if (paint.is === 'radial') return made('Glow', { x: thousandth(paint.x), y: thousandth(paint.y), isCircle: paint.circle && 'true', ...given })
  const angle = ((paint.angle % 360) + 360) % 360, way = TOWARDS[angle], isWhole = first?.at === 0 && last?.at === 1 && !more
  if (!way || paint.every !== undefined) return made('Slope', { ...given, every: paint.every !== undefined && px(paint.every) }, [number(angle)])
  // From left to right is what it does by itself, and so are two colours at the two ends.
  return made('LinearGradient', { ...(angle === 90 ? {} : { begin: `Alignment.${way[0]}`, end: `Alignment.${way[1]}` }), colors: given.colors, stops: !isWhole && given.stops })
}

// -- What lies behind something --
type Given = Readonly<Record<string, Dart | undefined | false>>
const farOf = (name: 'width' | 'height', size: Size): Given => (size.is === 'fixed' ? { [name]: px(size.px) } : size.is === 'part' ? { [name === 'width' ? 'wide' : 'high']: thousandth(size.of) } : {})
/** What one paint adds to a BoxDecoration. */
function givenBy(paint: Exclude<Paint, { is: 'tiles' }>, { ink, picture }: Paints): Given {
  if (paint.is === 'colour') return { color: ink(paint.colour) }
  if (paint.is === 'picture') return { image: made('DecorationImage', { image: picture(paint.picture), fit: fitOf(paint.fit) }) }
  return { gradient: gradientOf(paint, ink) }
}
/** What comes again and again in the end. */
const pieceOf = (paint: Paint): Paint => (paint.is === 'tiles' ? pieceOf(paint.of) : paint)
function tilesOf({ of, size, x, y, across, down }: Extract<Paint, { is: 'tiles' }>, paints: Paints, shape: Given, miss: Miss): Dart {
  if (of.is === 'tiles') return tilesOf(of, paints, shape, miss)
  if (size && of.is === 'picture' && (size.width.is === 'hug' || size.height.is === 'hug')) miss('a picture that comes again in a size that follows from its file', 'It is as large as the box on that side.', 'approximated')
  if (size) return made('Tiles', { ...farOf('width', size.width), ...farOf('height', size.height), x: x !== 0 && px(x), y: y !== 0 && px(y), across: !across && 'false', down: !down && 'false', ...shape }, [made('BoxDecoration', givenBy(of, paints))])
  if (of.is !== 'picture') return made('BoxDecoration', { ...givenBy(of, paints), ...shape })
  if (x || y) miss('a picture that comes again from a place of its own', 'It comes again from the corner.', 'approximated')
  return made('BoxDecoration', { image: made('DecorationImage', { image: paints.picture(of.picture), repeat: `ImageRepeat.${across && down ? 'repeat' : across ? 'repeatX' : down ? 'repeatY' : 'noRepeat'}`, alignment: 'Alignment.topLeft' }), ...shape })
}

/** Flutter says of a shadow by what radius it is blurred, and a browser by twice the deviation. */
const SPREAD = 0.57735, HALF = 0.5
const shadeOf = ({ x, y, blur, spread, colour }: Shade, ink: Ink): Dart => made('BoxShadow', { color: ink(colour), offset: (x !== 0 || y !== 0) && made('Offset', {}, [px(x), px(y)]), blurRadius: blur > 1 && px((blur / 2 - HALF) / SPREAD), spreadRadius: spread !== 0 && px(spread) })

const NAMES = ['top', 'right', 'bottom', 'left'] as const
type Side = (typeof NAMES)[number]
const isSame = (one: Edge, other: Edge): boolean => one.width === other.width && one.colour === other.colour && one.dashed === other.dashed
const sideOf = ({ width, colour }: Edge, ink: Ink): Dart => made('BorderSide', { color: ink(colour), width: width !== 1 && px(width) })
/** `by` is what draws them where a BoxDecoration does not. */
interface Lined { readonly border: Dart; readonly by?: 'Dashes' | 'Edges' }
/** Lines around something. Where they are not all alike, Flutter bends those of one colour only around a corner, and none around a round end. */
function linesOf(edges: Edges, ink: Ink, corners: 'square' | 'round' | 'full'): readonly Lined[] {
  const sides = NAMES.flatMap(side => { const edge = edges[side]; return edge ? [{ side, edge }] : [] }), first = sides[0]?.edge
  if (first && sides.length === NAMES.length && sides.every(({ edge }) => isSame(edge, first))) return [{ border: made('Border.fromBorderSide', {}, [sideOf(first, ink)]), ...(first.dashed ? { by: 'Dashes' } : {}) }]
  const lined = (all: typeof sides, by?: Lined['by']): readonly Lined[] => (all.length ? [{ border: made('Border', Object.fromEntries(all.map(({ side, edge }) => [side, sideOf(edge, ink)]))), ...(by ? { by } : {}) }] : [])
  const plain = sides.filter(({ edge }) => !edge.dashed), isBent = corners === 'full' || (corners === 'round' && new Set(plain.map(({ edge }) => edge.colour)).size > 1)
  return [...lined(plain, isBent ? 'Edges' : undefined), ...lined(sides.filter(({ edge }) => edge.dashed), 'Dashes')]
}

/** Whether nothing of what lies behind it can be seen. Of a picture nobody knows that here. */
const covers = (paint: Paint | undefined): boolean => paint !== undefined && (paint.is === 'colour' ? paint.colour.length < 9 : paint.is === 'picture' ? paint.fit !== 'contain' : paint.is !== 'tiles' && paint.stops.every(s => s.colour.length < 9))

export interface Worn {
  /** Behind what it holds, and on top of that. */
  readonly behind?: Dart
  readonly above?: Dart
  readonly corners?: Dart
  /** The room that its edges keep free by themselves. */
  readonly kept: Sides
  /** Drawings among its grounds, with all that lies on them. These have to be things, which stand behind what it holds. */
  readonly things: readonly Dart[]
}
/** `isFixed` is something that never comes out in another size. */
export function wornBy({ ground, edges, corners, shades, cuts }: Look, at: Area | undefined, isFixed: boolean, paints: Paints, miss: Miss): Worn {
  const { ink, svgs } = paints, isDrawing = (paint: Paint) => paint.is === 'picture' && svgs.has(paint.picture), low = ground.toReversed().filter(paint => {
    if (paint.is !== 'tiles' || !isDrawing(pieceOf(paint))) return true
    miss('a drawing that comes again and again', 'Flutter repeats a picture, and has no way to do so with an SVG.', 'dropped')
    return false
  })
  const drawn = low.findIndex(isDrawing), under = drawn < 0 ? low : low.slice(0, drawn)
  const outer = shades.filter(s => !s.inside).toReversed(), inner = shades.filter(s => s.inside).toReversed(), radii = radiiOf(corners, at), lines = linesOf(edges, ink, radii === undefined ? 'square' : isFull(corners, at) ? 'full' : 'round'), isOpaque = covers(under[0])
  const shape: Given = { borderRadius: radii }, layers: { given: Record<string, Dart | undefined | false>; whole?: Dart }[] = [], over: typeof layers = []
  /** What a BoxDecoration draws after what this has can go into the same. */
  const add = (given: Given, fits: (last: Given) => boolean) => { const last = layers.at(-1); if (last && !last.whole && fits(last.given)) Object.assign(last.given, given); else layers.push({ given: { ...given } }) }
  if (outer.length && !isOpaque) layers.push({ given: {}, whole: made('Falls', shape, [listed(outer.map(s => shadeOf(s, ink)))]) })
  for (const paint of under) {
    if (paint.is === 'tiles') layers.push({ given: {}, whole: tilesOf(paint, paints, shape, miss) })
    else add(givenBy(paint, paints), last => paint.is === 'picture' && !last['image'])
  }
  if (outer.length && isOpaque) layers[0]!.given['boxShadow'] = listed(outer.map(s => shadeOf(s, ink)))
  for (const one of inner) layers.push({ given: {}, whole: made('InnerShade', shape, [shadeOf(one, ink)]) })
  // What is cut at a round corner would cover the line that goes around it there.
  const isAbove = cuts && radii !== undefined && lines.length > 0, target = isAbove ? over : layers
  for (const { border, by } of lines) {
    const last = target.at(-1)
    if (by) target.push({ given: {}, whole: made(by, shape, [border]) })
    else if (last && !last.whole && !last.given['border']) last.given['border'] = border
    else target.push({ given: { border } })
  }
  const written = (all: typeof layers): Dart | undefined => {
    const [only, second] = all
    if (!only) return undefined
    if (!second && !only.whole) return made('BoxDecoration', { ...inOrder(only.given), ...(isCircle(corners, at, isFixed) ? { shape: 'BoxShape.circle' } : shape) })
    const each = all.map(one => one.whole ?? made('BoxDecoration', { ...inOrder(one.given), ...shape }))
    return second ? made('Layers', {}, [listed(each)]) : each[0]
  }
  const things = drawn < 0 ? [] : low.slice(drawn).map(paint => {
    if (paint.is !== 'picture' || !isDrawing(paint)) return made('Positioned.fill', { child: made('DecoratedBox', { decoration: paint.is === 'tiles' ? tilesOf(paint, paints, shape, miss) : made('BoxDecoration', { ...givenBy(paint, paints), ...shape }) }) })
    const fit = drawnFit(svgs.get(paint.picture)!, paint.fit)
    return made('Positioned.fill', { child: made('SvgPicture', { fit: fit !== 'contain' && fitOf(fit), excludeFromSemantics: 'true' }, [paints.drawing(paint.picture)]) })
  })
  const widths = Object.fromEntries(NAMES.map(side => [side, isAbove ? 0 : edges[side]?.width ?? 0])) as Record<Side, number>
  return { ...(layers.length ? { behind: written(layers)! } : {}), ...(over.length ? { above: written(over)! } : {}), ...(radii ? { corners: radii } : {}), kept: isAbove ? NOWHERE : widths, things }
}
/** As Flutter lists them itself. */
const ORDER = ['color', 'gradient', 'image', 'border', 'boxShadow']
const inOrder = (given: Given): Given => Object.fromEntries(ORDER.flatMap(name => (given[name] ? [[name, given[name]]] : [])))
