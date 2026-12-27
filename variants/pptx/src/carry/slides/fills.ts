// The ground of a box as fills of shapes, one for each of its pictures from the
// lowest, and whatever is no straight gradient left to a picture.
import type { Region } from '../../eyes/look.ts'
import { type Term, termsOf } from '../../syntax.ts'
import { type Four, four, inside, square } from './areas.ts'
import { type Gradient, gradientOf, over } from './gradients.ts'
import { SAME } from './place.ts'
import { type Laid, type Property, px, type Read, wayOf } from './read.ts'
import type { Paint } from './theme.ts'
import { lengthOf, listed, type Units, unitsIn } from './values.ts'
import { bordersOf, SIDES } from './windows.ts'

export type Fill = { readonly kind: 'plain'; readonly paint: Paint } | { readonly kind: 'gradient' } & Gradient
/** `box` is there for what covers only this. */
export interface Layer { readonly fill: Fill; readonly box?: Region }

/** The same fill where only so much of it is seen. */
export function dimmed(fill: Fill, share: number): Fill {
  const dim = (paint: Paint): Paint => ({ ...paint, alpha: paint.alpha * share })
  return fill.kind === 'plain' ? { kind: 'plain', paint: dim(fill.paint) } : { ...fill, stops: fill.stops.map(stop => ({ ...stop, paint: dim(stop.paint) })) }
}
export const isOpaque = (fill: Fill): boolean => (fill.kind === 'plain' ? fill.paint.alpha === 1 : fill.stops.every(stop => stop.paint.alpha === 1))

/** How far inside of its border box this part of it is: `padding-box` or `content-box`. */
export function insetsOf(one: Laid, part: string): Four<number> {
  const widths = bordersOf(one)
  return four(i => (part === 'border-box' ? 0 : widths[i] + (part === 'content-box' ? px(one, `padding-${SIDES[i]}`) : 0)))
}

/** What the lengths of a gradient follow. Others than these are rare there. */
function unitsOf(one: Laid, { root }: Read, { width, height }: Region): Units {
  const { zoom } = one, share = zoom / 100
  return { ...unitsIn(0, zoom), em: px(one, 'font-size'), rem: Number.parseFloat(root.style('font-size')) * zoom, vw: width * share, vh: height * share, vmin: Math.min(width, height) * share, vmax: Math.max(width, height) * share }
}

const NEAR = 0.5
/** Where a picture of a ground lies along one side, and whether it comes again and again: https://www.w3.org/TR/css-backgrounds-3/#background-position. */
interface Row { readonly from: number; readonly long: number; readonly again: boolean }
function rowOf(size: Term | undefined, place: Term | undefined, repeat: string, from: number, whole: number, zoom: number): Row | undefined {
  // A gradient has no size of its own, so with a word such as `cover`, and where nothing is said, it is as large as its place.
  const long = !size || size.kind === 'word' ? whole : lengthOf(size, unitsIn(whole, zoom)), at = long === undefined ? undefined : lengthOf(place, unitsIn(whole - long, zoom))
  return long === undefined || at === undefined ? undefined : { from: from + at, long, again: repeat !== 'no-repeat' }
}
/** What of it is seen between two points. There is nothing to say where it is seen more than once. */
function partOf({ from, long, again }: Row, first: number, last: number): readonly [from: number, to: number] | undefined {
  const isWhole = from <= first + NEAR && from + long >= last - NEAR
  return isWhole ? [first, last] : again ? undefined : [Math.max(first, from), Math.min(last, from + long)]
}

/** What lies on one colour is as good as painted with it, and stays one shape. */
const onto = (below: Fill | undefined, paint: Paint): Paint => (below?.kind === 'plain' && below.paint.alpha === 1 ? over(paint, below.paint) : paint)

/**
 * What a style lays over `box`, of which only `seen` is not under a border.
 * `by` is what places it: the element itself, or the root for the ground of a
 * page, which also lies on something. There is none for a pattern, for a
 * gradient that is not straight and for a picture.
 */
export function layersOf(one: Laid, by: Laid, box: Region, seen: Region, sheet: Region, read: Read, canvas?: Paint): readonly Layer[] | undefined {
  const { paintOf } = read, images = listed(one.style('background-image')), under: Fill | undefined = canvas && { kind: 'plain', paint: canvas }, plain = paintOf(one.style('background-color'))
  const layers: Layer[] = plain.alpha ? [{ fill: { kind: 'plain', paint: onto(under, plain) } }] : under ? [{ fill: under }] : []
  for (const [i, image] of [...images.entries()].reverse()) {
    if (image === 'none') continue
    const of = (name: Property): string => { const all = listed(one.style(name)); return all[i % all.length] ?? '' }
    // In a box that is turned nothing stays with the sheet: https://www.w3.org/TR/css-transforms-1/#transform-rendering.
    const place = of('background-attachment') === 'fixed' && wayOf(one) === SAME ? sheet : inside(square(by.box), insetsOf(by, of('background-origin'))).box, [across, down] = termsOf(of('background-size')), repeat = of('background-repeat'), [x = '', y = x] = repeat === 'repeat-x' ? ['repeat', 'no-repeat'] : repeat === 'repeat-y' ? ['no-repeat', 'repeat'] : repeat.split(' ')
    const row = rowOf(across, termsOf(of('background-position-x'))[0], x, place.x, place.width, by.zoom), column = rowOf(down, termsOf(of('background-position-y'))[0], y, place.y, place.height, by.zoom), wide = row && partOf(row, seen.x, seen.x + seen.width), high = column && partOf(column, seen.y, seen.y + seen.height)
    if (!row || !column || !wide || !high || of('background-blend-mode') !== 'normal') return undefined
    const part = { x: wide[0], y: high[0], width: wide[1] - wide[0], height: high[1] - high[0] }, isWhole = part.width === seen.width && part.height === seen.height
    if (part.width <= 0 || part.height <= 0) continue
    const below = layers.at(-1), joined = isWhole && below && !below.box && below.fill.kind === 'plain' && below.fill.paint.alpha === 1 ? below.fill : undefined
    const gradient = gradientOf(image, one.style('color'), colour => onto(joined, paintOf(colour)), { x: row.from, y: column.from, width: row.long, height: column.long }, isWhole ? box : part, unitsOf(one, read, sheet))
    if (!gradient) return undefined
    if (joined) layers.pop()
    // A gradient from one colour to the same is how a style lays a plain box over a ground.
    const [first] = gradient.stops, isPlain = first && gradient.stops.every(({ paint }) => paint.colour === first.paint.colour && paint.alpha === first.paint.alpha)
    layers.push({ fill: isPlain ? { kind: 'plain', paint: first.paint } : { kind: 'gradient', ...gradient }, ...(isWhole ? {} : { box: part }) })
  }
  return layers
}
