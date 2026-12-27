// The straight gradients of CSS as those of DrawingML: colours along a line
// through a box, which is as long as the box is in its direction. That is so in
// both (https://www.w3.org/TR/css-images-3/#linear-gradients, and 20.1.8.41 of
// ECMA-376-1 where nothing is scaled), and LibreOffice and ONLYOFFICE do it.
import type { Region } from '../../eyes/look.ts'
import { parted, type Term, termsOf } from '../../syntax.ts'
import type { Paint } from './theme.ts'
import { lengthOf, type Units } from './values.ts'

/** A colour, and where it stands on the way from 0 to 1. */
export interface Stop { readonly at: number; readonly paint: Paint }
/** `turn` is that of its way, in degrees, clockwise from one that goes to the right. */
export interface Gradient { readonly turn: number; readonly stops: readonly Stop[] }

const COLOUR = /^(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color|color-mix|light-dark)$/, isWord = (term: Term | undefined, word: string) => term?.kind === 'word' && term.text.toLowerCase() === word

interface Written { readonly towards: readonly Term[]; readonly space: string; readonly stops: readonly { readonly colour: string; readonly place?: Term }[] }
/** `own` is the colour of the letters. There is none for one that goes round a point, repeats itself, or bends on the way between two colours. */
function writtenIn(image: string, own: string): Written | undefined {
  const [gradient] = termsOf(image)
  if (gradient?.kind !== 'call' || gradient.name !== 'linear-gradient') return undefined
  const parts = parted(gradient.inside, ','), first = parts[0] ?? [], at = first.findIndex(term => isWord(term, 'in')), says = at >= 0 || first[0]?.kind === 'number' || isWord(first[0], 'to'), said = says ? parts.slice(1) : parts
  const stops = said.flatMap(([colour, ...places]) => {
    const named = colour && { colour: image.slice(colour.from, colour.to).replace(/\bcurrentcolor\b/gi, own) }
    return named && places.length ? places.map(place => ({ ...named, place })) : named ? [named] : []
  })
  if (stops.length < 2 || !said.every(([colour]) => colour?.kind === 'word' || (colour?.kind === 'call' && COLOUR.test(colour.name)))) return undefined
  // Two colours of the old kind meet in sRGB, and any other two in Oklab, unless the gradient says where: https://www.w3.org/TR/css-color-4/#interpolation-space.
  const from = first[at + 1]?.from, space = at >= 0 && from !== undefined ? image.slice(from, first.at(-1)?.to) : stops.every(({ colour }) => colour.startsWith('rgb')) ? 'srgb' : 'oklab'
  return { towards: says ? first.slice(0, at < 0 ? first.length : at) : [], space, stops }
}

/** The window of PowerPoint for these has room for so many: https://support.microsoft.com/en-us/office/graphics-visuals/add-a-gradient-color-to-a-shape. */
const MOST = 10
/** On the way from each colour to the next, those that a browser would show there. */
function between({ space, stops }: Written): readonly (readonly string[])[] {
  const steps = Math.max(1, Math.floor((MOST - 1) / (stops.length - 1))), WHOLE = 100
  return stops.slice(1).map(({ colour }, i) => Array.from({ length: steps - 1 }, (_, k) => { const share = ((k + 1) * WHOLE) / steps; return `color-mix(in ${space}, ${stops[i]?.colour ?? colour} ${WHOLE - share}%, ${colour} ${share}%)` }))
}
/** Every colour that has to be known to write this gradient. */
export function coloursIn(image: string, own: string): readonly string[] {
  const written = writtenIn(image, own)
  return written ? [...written.stops.map(stop => stop.colour), ...between(written).flat()] : []
}

/** The way of a gradient in a box of this size, one px long. A corner is where the colour in the middle goes from one of the other two to the last. */
function wayIn(towards: readonly Term[], { width, height }: Region): readonly [across: number, down: number] {
  const ROUND: Readonly<Record<string, number>> = { deg: 360, grad: 400, rad: 2 * Math.PI, turn: 1 }, [angle] = towards, to = (word: string) => towards.some(term => isWord(term, word))
  if (angle?.kind === 'number') { const turn = (angle.value / (ROUND[angle.unit] ?? NaN)) * 2 * Math.PI; return [Math.sin(turn), -Math.cos(turn)] }
  const across = to('right') ? 1 : to('left') ? -1 : 0, down = to('top') ? -1 : to('bottom') || !across ? 1 : 0, long = Math.hypot(height, width)
  return across && down ? [(across * height) / long, (down * width) / long] : [across, down]
}
/** How far from its middle a box reaches along a way. */
const reach = ({ width, height }: Region, [across, down]: readonly [number, number]): number => (Math.abs(across) * width + Math.abs(down) * height) / 2
const middleOn = ({ x, y, width, height }: Region, [across, down]: readonly [number, number]): number => (x + width / 2) * across + (y + height / 2) * down

const CHANNELS = [0, 2, 4] as const
const channels = ({ colour }: Paint): readonly number[] => CHANNELS.map(i => Number.parseInt(colour.slice(i, i + 2), 16))
const inDigits = (values: readonly number[]): string => values.map(n => Math.round(n).toString(16).padStart(2, '0')).join('').toUpperCase()
/** A colour on the way from one to another, as a presentation has it there: each of its numbers by itself. */
function along(one: Paint, other: Paint, share: number): Paint { const there = channels(other); return { colour: inDigits(channels(one).map((n, i) => n + ((there[i] ?? n) - n) * share)), alpha: one.alpha + (other.alpha - one.alpha) * share } }
/** What is seen of a colour that lies on another that is not clear. */
export const over = (top: Paint, below: Paint): Paint => ({ ...along(below, { ...top, alpha: 1 }, top.alpha), alpha: 1 })

/** Two colours, with those between them where a straight way from one to the other looks otherwise. */
function stretch(from: Stop, to: Stop, middle: readonly Paint[]): readonly Stop[] {
  // What is wholly clear has the colour of what is beside it, since it would show on the way.
  const SEEN = 2, first = middle[0] ?? to.paint, last = middle.at(-1) ?? from.paint, one: Paint = from.paint.alpha ? from.paint : { colour: first.colour, alpha: 0 }, other: Paint = to.paint.alpha ? to.paint : { colour: last.colour, alpha: 0 }
  const shareOf = (k: number) => (k + 1) / (middle.length + 1), isSame = middle.every((paint, k) => { const there = along(one, other, shareOf(k)), want = channels(paint); return channels(there).every((n, i) => Math.abs(n - (want[i] ?? n)) * paint.alpha <= SEEN) })
  return [{ at: from.at, paint: one }, ...(isSame || from.at === to.at ? [] : middle.map((paint, k) => ({ at: from.at + (to.at - from.at) * shareOf(k), paint }))), { at: to.at, paint: other }]
}

/** The part of it that lies between 0 and 1. */
function cut(stops: readonly Stop[]): readonly Stop[] {
  // No file tells places that are nearer to each other.
  const NEAR = 1e-5, first = stops[0], last = stops.at(-1)
  if (!first || !last || (first.at >= 0 && last.at <= 1)) return stops
  const edge = (at: number): Stop => {
    const i = stops.findIndex(stop => stop.at > at), after = stops[i] ?? last, before = stops[i - 1] ?? after
    return { at, paint: before === after ? after.paint : along(before.paint, after.paint, (at - before.at) / (after.at - before.at)) }
  }
  return [edge(0), ...stops.filter(({ at }) => at > NEAR && at < 1 - NEAR), edge(1)]
}

/** The gradient that is laid over `tile`, as a shape that covers `box` has it. */
export function gradientOf(image: string, own: string, paintOf: (colour: string) => Paint, tile: Region, box: Region, units: Units): Gradient | undefined {
  const written = writtenIn(image, own)
  if (!written) return undefined
  const way = wayIn(written.towards, tile), whole = 2 * reach(tile, way), long = 2 * reach(box, way), begin = middleOn(tile, way) - whole / 2 - (middleOn(box, way) - long / 2), { stops } = written, places: number[] = []
  const said = stops.map(({ place }, i) => (place ? lengthOf(place, { ...units, '%': whole / 100 }) : i === 0 ? 0 : i === stops.length - 1 ? whole : undefined))
  if (Number.isNaN(whole) || stops.some(({ place }, i) => place && said[i] === undefined)) return undefined
  // A colour without a place is as far from the one before it as from the next, and none stands before one that is ahead of it: https://www.w3.org/TR/css-images-4/#color-stop-fixup.
  for (const [i, place] of said.entries()) {
    const before = places[i - 1] ?? -Infinity, next = said.findIndex((other, k) => k > i && other !== undefined)
    places.push(Math.max(before, place ?? before + (Math.max(before, said[next] ?? whole) - before) / (next - i + 1)))
  }
  const placed = stops.map(({ colour }, i): Stop => ({ at: (begin + (places[i] ?? 0)) / long, paint: paintOf(colour) })), middles = between(written)
  const all = placed.slice(1).flatMap((to, i) => stretch(placed[i] ?? to, to, (middles[i] ?? []).map(paintOf))).filter((stop, i, list) => { const last = list[i - 1]; return !last || last.at !== stop.at || last.paint.colour !== stop.paint.colour || last.paint.alpha !== stop.paint.alpha })
  return { turn: (Math.atan2(way[1], way[0]) * 180) / Math.PI, stops: cut(all) }
}
