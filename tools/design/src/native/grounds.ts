// What lies behind the things of an element: colours, gradients and pictures.
// Over all of it they are what it wears. One with a size of its own comes again
// and again, or is there once, as a thing that stands behind the others.
import type { Hex } from '../colour.ts'
import { type Area, backgroundUrls, type LayoutBox } from '../eyes/layout.ts'
import { tenth } from './areas.ts'
import { BARE, type Corners, type End, FILLS, type Free, type Node, NOWHERE, type Paint, type Part, PLAINLY, type Size, type Stop } from './screen.ts'
import { colourOf, edgeWidths, isHex, isPx, listed, type Miss, partIn, px } from './styles.ts'

type Room = Pick<Area, 'w' | 'h'>
/** The name of a picture by its address. */
/** `called` is the name for one that no file has yet. */
export type PictureAt = (address: string, called?: string) => string | undefined
export interface Ground {
  /** The first one lies on top. */
  readonly ground: readonly Paint[]
  /** What stands on that, from the lowest on. */
  readonly pieces: readonly Free[]
}

// -- Gradients --
const TOWARDS: Readonly<Record<string, number>> = { 'to top': 0, 'to right': 90, 'to bottom': 180, 'to left': 270 }
/** In degrees. Towards a corner it depends on the box. */
function angleIn(first: string, { w, h }: Room): number | undefined {
  if (first in TOWARDS) return TOWARDS[first]
  const corner = /^to (?:(top|bottom) (left|right)|(left|right) (top|bottom))$/.exec(first)
  if (corner) {
    const up = (corner[1] ?? corner[4]) === 'top', right = (corner[2] ?? corner[3]) === 'right', slope = (Math.atan2(h, w) * 180) / Math.PI
    return up ? (right ? slope : 360 - slope) : right ? 180 - slope : 180 + slope
  }
  const turned = /^(-?[\d.]+)(deg|turn|rad)$/.exec(first)
  return turned ? Number(turned[1]) * (turned[2] === 'turn' ? 360 : turned[2] === 'rad' ? 180 / Math.PI : 1) : undefined
}

/** The colours of a gradient, each at its share of a way that is so long. None stands before the one ahead of it, and where one has no place of its own, it stands between its neighbours. */
function stopsIn(parts: readonly string[], long: number): Stop[] | undefined {
  const placed: { colour: Hex; at: number | undefined }[] = []
  let least = -Infinity
  for (const part of parts) {
    const [colour = '', ...places] = listed(part, ' '), all = places.map(lengthOf)
    if (!isHex(colour) || !all.every(one => one !== undefined)) return undefined
    const at = all.map(one => (least = Math.max(least, long ? inPx(one, long) / long : one.of)))
    placed.push(...(at.length ? at.map(one => ({ colour, at: one })) : [{ colour, at: undefined }]))
  }
  if (placed.length < 2) return undefined
  placed[0]!.at ??= 0
  placed.at(-1)!.at ??= 1
  return placed.map(({ colour, at }, i) => {
    if (at !== undefined) return { colour, at }
    const before = placed.findLastIndex((p, j) => j < i && p.at !== undefined), after = placed.findIndex((p, j) => j > i && p.at !== undefined), a = placed[before]!.at!, b = placed[after]!.at!
    return { colour, at: a + ((b - a) * (i - before)) / (after - before) }
  })
}

/** What is between two colours, of which a clear one says little. */
function between(one: Hex, other: Hex, share: number): Hex {
  const [a, b] = [one, other].map(hex => [1, 3, 5, 7].map(i => parseInt(hex.slice(i, i + 2) || 'ff', 16))) as [number[], number[]], full = a[3]! + (b[3]! - a[3]!) * share
  return `#${[0, 1, 2].map(i => (full ? (a[i]! * a[3]! * (1 - share) + b[i]! * b[3]! * share) / full : 0)).concat(full === 255 ? [] : full).map(n => Math.round(n).toString(16).padStart(2, '0')).join('')}`
}
/** A gradient ends with its box. Of a colour that stands farther out, the end has as much as there is of it by then. */
function within(stops: readonly Stop[]): readonly Stop[] {
  const colourAt = (end: number): Hex => {
    const i = stops.findIndex(s => s.at > end), next = stops[i], last = stops[i - 1]
    return next && last ? between(last.colour, next.colour, (end - last.at) / (next.at - last.at)) : (next ?? stops.at(-1)!).colour
  }
  const inside = stops.filter(s => s.at >= 0 && s.at <= 1), first = inside[0], last = inside.at(-1)
  return [...(first === stops[0] ? [] : [{ at: 0, colour: colourAt(0) }]), ...inside, ...(last === stops.at(-1) ? [] : [{ at: 1, colour: colourAt(1) }])]
}

const CLEAR = /^#[\da-f]{6}00$/
const hueOf = (colour: Hex): Hex => `#${colour.slice(1, 7)}`
/** So many steps lead from one colour to another of which there is more or less. With four, what one sees is nowhere farther than 3 of 255 from what a browser shows. */
const STEPS = 4
/** The colours between two, where there is not as much of both. Each has as many times as much as the one before it, since the way bends most where there is least. */
function onTheWay(one: Stop, next: Stop): readonly Stop[] {
  const [from, to] = [one, next].map(({ colour }) => parseInt(colour.slice(7) || 'ff', 16)) as [number, number]
  if (!from || !to || from === to || one.at === next.at || hueOf(one.colour) === hueOf(next.colour)) return []
  return Array.from({ length: STEPS - 1 }, (_, k) => {
    const share = (from * (to / from) ** ((k + 1) / STEPS) - from) / (to - from)
    return { at: one.at + (next.at - one.at) * share, colour: between(one.colour, next.colour, share) }
  })
}
/** The colours of a gradient for what mixes red, green, blue and how much there is of them each on its own, as Flutter does and an iPhone with React Native. A browser takes as much of a colour as there is of it. So a clear one, which a browser tells of as black, has the red, green and blue of its neighbours there, and between two of which there is not as much stand some more. */
export const spelledOut = (stops: readonly Stop[]): readonly Stop[] => stops.flatMap((stop, i): readonly Stop[] => {
  const before = stops[i - 1], next = stops[i + 1]
  if (!CLEAR.test(stop.colour)) return [stop, ...(next ? onTheWay(stop, next) : [])]
  const beside = [before, next].flatMap((one): readonly Hex[] => (one && !CLEAR.test(one.colour) ? [`${hueOf(one.colour)}00`] : []))
  return beside.length ? [...new Set(beside)].map(colour => ({ ...stop, colour })) : [stop]
})

const SHARES: Readonly<Record<string, number>> = { left: 0, top: 0, center: 0.5, right: 1, bottom: 1 }
/** Where a radial gradient begins, and how far it goes from there: to the farthest corner, or a circle to so much of that. */
function centreIn(first: string, { w, h }: Room): { readonly x: number; readonly y: number; readonly long: number; readonly circle: number | undefined } {
  const [shape = '', at = ''] = first.split(/\bat /), said = at.trim().split(/\s+/), isTurned = /^(top|bottom)$/.test(said[0] ?? '') || /^(left|right)$/.test(said[1] ?? '')
  const share = (value: string | undefined, side: number) => (!value ? 0.5 : SHARES[value] ?? (value.endsWith('%') ? px(value) / 100 : side ? px(value) / side : 0.5)), [a, b] = isTurned ? said.toReversed() : said, x = share(a, w), y = share(b, h)
  const across = [x * w, (1 - x) * w].map(Math.abs), down = [y * h, (1 - y) * h].map(Math.abs), farthest = Math.hypot(Math.max(...across), Math.max(...down)), size = /closest-side|farthest-side|closest-corner|[\d.]+px/.exec(shape)?.[0]
  if (!shape.includes('circle') && !isPx(shape.trim())) return { x, y, long: Math.SQRT2 * Math.max(...across), circle: undefined }
  const long = size === undefined ? farthest : size === 'closest-side' ? Math.min(...across, ...down) : size === 'farthest-side' ? Math.max(...across, ...down) : size === 'closest-corner' ? Math.hypot(Math.min(...across), Math.min(...down)) : px(size)
  return { x, y, long, circle: farthest ? long / farthest : 1 }
}

const HEAD = /^(repeating-)?(linear|radial)-gradient\((.*)\)$/s
export function gradientOf(image: string, box: Room): Paint | undefined {
  const [, again, kind, inside = ''] = HEAD.exec(image) ?? []
  if (!kind) return undefined
  const parts = listed(inside), first = parts[0] ?? ''
  if (kind === 'linear') {
    const said = angleIn(first, box), angle = said ?? 180, turn = (angle * Math.PI) / 180, long = Math.abs(box.w * Math.sin(turn)) + Math.abs(box.h * Math.cos(turn)), stops = stopsIn(said === undefined ? parts : parts.slice(1), long)
    if (!stops) return undefined
    if (!again) return { is: 'linear', angle, stops: within(stops) }
    const end = stops.at(-1)!.at
    return end && !stops[0]!.at ? { is: 'linear', angle, stops: stops.map(s => ({ ...s, at: s.at / end })), every: end * long } : undefined
  }
  // An ellipse that ends at the farthest corner is the usual one. One of another size is drawn as that.
  const hasShape = !isHex(first.split(/\s+/)[0] ?? ''), { x, y, long, circle } = centreIn(hasShape ? first : '', box), stops = again ? undefined : stopsIn(hasShape ? parts.slice(1) : parts, long)
  return stops && { is: 'radial', x, y, ...(circle === undefined ? { stops: within(stops) } : { stops: within(stops.map(s => ({ ...s, at: s.at * circle }))), circle: true }) }
}

// -- Places and sizes --
const START: Part = { is: 'part', of: 0 }, MIDDLE: Part = { is: 'part', of: 0.5 }, ALL: Part = { is: 'part', of: 1 }
/** So much of a side, and so many px more. None for `auto`. */
const lengthOf = (value: string | undefined): Part | undefined => (value === undefined ? undefined : isPx(value) ? { is: 'part', of: 0, and: px(value) } : partIn(value))
const inPx = ({ of, and = 0 }: Part, side: number): number => of * side + and
const sizeOf = ({ of, and = 0 }: Part): Size => (of === 1 && !and ? FILLS : of ? { is: 'part', of, ...(and ? { and } : {}) } : { is: 'fixed', px: tenth(and) })

/** How far from the left and from the top, as a share of the room that is left there. */
function placeOf(value: string): readonly [Part, Part] {
  const all: Part[] = []
  let from: string | undefined
  for (const word of listed(value, ' ')) {
    if (/^(left|right|top|bottom)$/.test(word)) { from = word; continue }
    const { of, and = 0 } = lengthOf(word) ?? MIDDLE, isBack = from === 'right' || from === 'bottom'
    all.push({ is: 'part', of: isBack ? 1 - of : of, and: isBack ? -and : and })
    from = undefined
  }
  return [all[0] ?? START, all[1] ?? MIDDLE]
}
/** One side of a picture follows from the other, and both are those of its file where nothing is said of them. */
function sizesOf(value: string, room: Room, file: Room | null | undefined): readonly [Part, Part] | undefined {
  const [first, second] = listed(value, ' '), wide = lengthOf(first), high = lengthOf(second), fixed = (and: number): Part => ({ is: 'part', of: 0, and })
  if (wide && high) return [wide, high]
  // A gradient takes the available room. A picture with an automatic
  // dimension needs a real intrinsic size, even when only one side is auto.
  if (file === undefined) return [wide ?? ALL, high ?? ALL]
  if (!file || !file.w || !file.h) return undefined
  const ratio = file.w / file.h
  return [wide ?? fixed(high ? inPx(high, room.h) * ratio : file.w), high ?? fixed(wide ? inPx(wide, room.w) / ratio : file.h)]
}
const NEAR: readonly (readonly [share: number, end: End])[] = [[0, 'start'], [0.5, 'center'], [1, 'end']]
/** At which end of its room something stands, and how far off that on this frame. */
function endOf(place: Part, free: number): { readonly end: End; readonly off: number } {
  const [share, end] = NEAR.toSorted(([a], [b]) => Math.abs(place.of - a) - Math.abs(place.of - b))[0]!
  return { end, off: tenth(inPx(place, free) - share * free) }
}
/** What keeps it so far off. What stands in the middle moves by half of that. */
const heldOff = (end: End, off: number): readonly [before: number, after: number] => (end === 'start' ? [off, 0] : end === 'end' ? [0, -off || 0] : off > 0 ? [2 * off, 0] : [0, -2 * off || 0])

const BLANK = { is: 'column', gap: 0, along: 'start', across: 'stretch', scrolls: false, kids: [] } as const, SILENT = { silent: true } as const
/** What shows a paint in the size that it is given. */
const shown = (paint: Paint): Pick<Node, 'look' | 'means'> & ({ readonly is: 'picture'; readonly picture: string; readonly fit: 'fill' } | typeof BLANK) =>
  (paint.is === 'picture' && paint.fit === 'fill' ? { look: BARE, means: SILENT, is: 'picture', picture: paint.picture, fit: 'fill' } : { look: { ...BARE, ground: [paint] }, means: SILENT, ...BLANK })

interface Laid { readonly paint: Paint; /** Once, at a place of its own. */ readonly piece?: Node; readonly isOver?: boolean }
export function groundOf({ style, files = [] }: Pick<LayoutBox, 'style' | 'files'>, at: Room, corners: Corners, pictureAt: PictureAt, miss: Miss): Ground {
  const colour = colourOf(style['background-color']), edges = edgeWidths(style), room: Room = { w: at.w - edges.left - edges.right, h: at.h - edges.top - edges.bottom }
  const images = style['background-image'] ?? 'none'
  const byAddress = files.length ? new Map(backgroundUrls(images).map((url, index) => [url, files[index]] as const)) : undefined
  const said = (property: string, usual: string, i: number): string => { const all = listed(style[property] ?? usual); return all[i % all.length] ?? usual }
  const laid = listed(images).flatMap((image, i): readonly Laid[] => {
    if (image === 'none') return []
    const address = /^url\("([^]*)"\)$/.exec(image)?.[1]?.replace(/\\(.)/g, '$1')
    const file = address === undefined ? undefined : byAddress?.get(address)
    if (file === null) { miss(`background image ${i + 1}`, 'The browser could not decode it.'); return [] }
    const picture = address === undefined ? undefined : pictureAt(address)
    if (address !== undefined && picture === undefined) { miss('a picture in its ground', 'The design has no picture of that name.'); return [] }
    const size = said('background-size', 'auto', i), [left, top] = placeOf(said('background-position', '0% 0%', i)), again = said('background-repeat', 'repeat', i), [x = '', y = x] = again.split(' ')
    if (picture !== undefined && (size === 'cover' || size === 'contain')) {
      if (left.of !== 0.5 || top.of !== 0.5) miss('where a picture behind it stands', 'Its middle is seen.', 'approximated')
      return [{ paint: { is: 'picture', picture, fit: size } }]
    }
    const sides = sizesOf(size, room, address === undefined ? undefined : file ?? null)
    if (!sides) { miss(`background image ${i + 1}`, 'Its automatic size needs the dimensions of the original picture.'); return [] }
    const [wide, high] = sides, w = inPx(wide, room.w), h = inPx(high, room.h), isAsWide = Math.abs(w - room.w) < 0.5, isAsHigh = Math.abs(h - room.h) < 0.5
    const paint: Paint | undefined = picture === undefined ? gradientOf(image, { w, h }) : { is: 'picture', picture, fit: 'fill' }, isOwn = picture !== undefined && size === 'auto'
    if (!paint) { miss('a gradient', `Nothing here can say "${image.slice(0, 60)}".`); return [] }
    if (isAsWide && isAsHigh) return [{ paint }]
    const across = !isAsWide && x !== 'no-repeat' && again !== 'repeat-y', down = !isAsHigh && y !== 'no-repeat' && again !== 'repeat-x', from = { x: inPx(left, room.w - w), y: inPx(top, room.h - h) }
    if (!w || !h) return []
    if (across || down) {
      // One of them begins there, and all of them go on under the edges as well.
      const begins = (place: number, edge: number, side: number, goes: boolean) => tenth(goes ? (((place + edge) % side) + side) % side : place + edge)
      return [{ paint: { is: 'tiles', of: paint, ...(isOwn && across && down ? {} : { size: { width: sizeOf(wide), height: sizeOf(high) } }), ...(file?.w && file.h ? { file } : {}), x: begins(from.x, edges.left, w, across), y: begins(from.y, edges.top, h, down), across, down } }]
    }
    const beside = endOf(left, room.w - w), below = endOf(top, room.h - h), [before, after] = heldOff(beside.end, beside.off), [above, under] = heldOff(below.end, below.off)
    const one = { ...PLAINLY, ...shown(paint), width: sizeOf(wide), height: sizeOf(high), apart: { top: above, right: after, bottom: under, left: before } } as Node
    return [{ paint, isOver: from.x < -0.5 || from.y < -0.5 || from.x + w > room.w + 0.5 || from.y + h > room.h + 0.5, piece: { ...PLAINLY, is: 'row', gap: 0, along: beside.end, across: below.end, scrolls: false, width: FILLS, height: FILLS, kids: [one] } }]
  })
  const lowest = laid.findLastIndex(one => one.piece), ground: readonly Paint[] = [...laid.slice(lowest + 1).map(one => one.paint), ...(colour ? [{ is: 'colour', colour } as const] : [])]
  // What lies on one of them is a piece as well, over all of it.
  const behind = (node: Node, inside = edges): Free => ({ held: false, node, from: { top: { px: inside.top }, right: { px: inside.right }, bottom: { px: inside.bottom }, left: { px: inside.left } } })
  const pieces = laid.slice(0, lowest + 1).toReversed().map(({ paint, piece }) => (piece ? behind(piece) : behind({ ...PLAINLY, ...shown(paint), width: FILLS, height: FILLS } as Node, NOWHERE)))
  // Its corners cut them, and so do its sides.
  const isCut = pieces.length > 0 && (corners.some(Boolean) || laid.some(one => one.isOver))
  return { ground, pieces: isCut ? [behind({ ...PLAINLY, ...BLANK, look: { ...BARE, corners, cuts: true }, width: FILLS, height: FILLS, under: pieces }, NOWHERE)] : pieces }
}
