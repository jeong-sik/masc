// What a box has around its ground, as forms: its border and its shadows. A
// form is a line where one can have these corners. Whatever has no blur can
// be drawn as it is, if need be as an outline with a hole.
import { type Area, atSide, BEFORE, evenly, type Four, four, grown, inside, NEXT, pointsOf, shared, shifted, type Side, square, stripOf, surface } from './areas.ts'
import type { Fill } from './fills.ts'
import type { Paint } from './theme.ts'

/** `look` is in the words of CSS, such as `dashed`. */
export interface Line { readonly width: number; readonly look: string; readonly paint: Paint }
/** A shadow. It is `grown` by so much on every side before it is blurred. */
export interface Shade { readonly paint: Paint; readonly right: number; readonly down: number; readonly blur: number; readonly grown: number }
/** What is painted in one go, where it lies flat. A box without a height, or without a width, is a straight line. What lies in `hole` is left clear. */
export interface Form { readonly area: Area; readonly hole?: Area | undefined; readonly fill?: Fill | undefined; readonly line?: Line | undefined; readonly shade?: Shade | undefined }
/** Where forms are drawn. `seen` is what of an area no box around it hides. `isEven` says that a line is as thick on every side there. */
export interface Place { readonly seen: (area: Area) => Area | undefined; readonly isEven: boolean }

/** What lies between two outlines, in one colour. */
function holed(outer: Area, inner: Area | undefined, paint: Paint, { seen }: Place): readonly Form[] {
  const UNSEEN = 0.01, area = seen(outer), hole = inner && inner.box.width && inner.box.height ? seen(inner) : undefined
  return area && surface(pointsOf(area)) - (hole ? surface(pointsOf(hole)) : 0) > UNSEEN ? [{ area, hole, fill: { kind: 'plain', paint } }] : []
}

/** What lies between two outlines that are as far apart as a line is wide. There is none for a line with gaps that has other corners than these, or that is cut. */
function band(outer: Area, inner: Area, line: Line, place: Place): readonly Form[] | undefined {
  const NEAR = 0.01, { width } = line, isLine = outer.corners.every((round, i) => round.every((r, axis) => { const left = inner.corners[i]?.[axis] ?? 0; return (!r && !left) || (r > width / 2 && Math.abs(left - Math.max(0, r - width)) < NEAR) }))
  return isLine && place.isEven && place.seen(outer) === outer ? [{ area: inside(outer, evenly(width / 2)), line }] : line.look === 'solid' ? holed(outer, inner, line.paint, place) : undefined
}

/** The looks of a border that have no light and no shade. */
const PLAIN = /^(solid|dashed|dotted|double)$/
const isAlike = (one: Paint, other: Paint) => one.colour === other.colour && one.alpha === other.alpha
/** The lines that one line is, each so far from the outside. Two make a double one where there is room for them (GetDoubleBorderStripeWidth in border_edge.cc). */
function linesOf(line: Line): readonly { readonly from: number; readonly line: Line }[] {
  const LEAST = 3, { width, paint } = line, solid = (from: number, to: number) => ({ from, line: { width: to - from, look: 'solid', paint } })
  return line.look !== 'double' ? [{ from: 0, line }] : width < LEAST ? [solid(0, width)] : [solid(0, Math.round(width / 3)), solid(Math.round((2 * width) / 3), width)]
}

/** A border, from the lowest. The first form is the only one where it is the same all around. There is none for one that has light and shade, or gaps at a corner that is round or belongs to two colours. */
export function borderOf(whole: Area, lines: Four<Line>, place: Place): readonly Form[] | undefined {
  // Two sides that look different meet in a slant, which nobody sees where one of them is as thin as this.
  const THIN = 3, sides = four(i => i).filter(i => lines[i].width && lines[i].paint.alpha), [first] = sides, widths = four(i => lines[i].width), padding = inside(whole, widths)
  if (first === undefined) return []
  const { look, width, paint } = lines[first], joins = (one: Side, other: Side) => Math.min(lines[one].width, lines[other].width) <= THIN || (isAlike(lines[one].paint, lines[other].paint) && lines[one].paint.alpha === 1 && lines[one].look !== 'double' && lines[other].look !== 'double')
  if (sides.some(i => !PLAIN.test(lines[i].look))) return undefined
  if (sides.length === lines.length && sides.every(i => lines[i].look === look && lines[i].width === width && isAlike(lines[i].paint, paint))) {
    const all = linesOf(lines[first]).map(({ from, line }) => band(inside(whole, evenly(from)), inside(whole, evenly(from + line.width)), line, place))
    return all.includes(undefined) ? undefined : all.flatMap(forms => forms ?? [])
  }
  if (sides.every(i => [i, NEXT[i]].every(corner => !whole.corners[corner][0]) && joins(i, NEXT[i]) && joins(i, BEFORE[i]))) {
    const strips = sides.flatMap(i => linesOf(lines[i]).flatMap(({ from, line }) => { const area = place.seen(square(stripOf(whole.box, i, line.width, from))); return area ? [{ side: i, area, line }] : [] }))
    return strips.some(({ area, line }) => area.points && line.look !== 'solid') ? undefined : strips.map(({ side, area, line }): Form => {
      const { x, y, width: wide, height: high } = area.box
      return area.points ? { area, fill: { kind: 'plain', paint: line.paint } } : { area: square(side % 2 ? { x: x + wide / 2, y, width: 0, height: high } : { x, y: y + high / 2, width: wide, height: 0 }), line }
    })
  }
  if (sides.some(i => lines[i].look !== 'solid')) return undefined
  // The colour of most sides goes all around, and what hides it lies on it. A side that has room and no colour stays clear.
  const like = (side: Side) => sides.filter(i => isAlike(lines[i].paint, lines[side].paint)), base = sides.toSorted((a, b) => like(b).length - like(a).length)[0] ?? first, others = sides.filter(i => !isAlike(lines[i].paint, lines[base].paint)), isHidden = others.every(i => lines[i].paint.alpha === 1) && lines.every(line => !line.width || line.paint.alpha)
  return [...(isHidden ? holed(whole, padding, lines[base].paint, place) : []), ...(isHidden ? others : sides).flatMap(i => { const outer = atSide(whole, whole, widths, i); return outer ? holed(outer, atSide(padding, whole, widths, i), lines[i].paint, place) : [] })]
}

/** One without a blur, as forms, from the lowest. A box throws it around itself, or into itself from its edge. */
function sharp({ paint, right, down, grown: by }: Shade, edge: Area, isInner: boolean, place: Place): readonly Form[] {
  const less = isInner ? by : -by, other = shifted(less < 0 ? grown(edge, -less) : inside(edge, evenly(less)), right, down), line = { width: by, look: 'solid', paint }
  if (!right && !down) return (isInner ? band(edge, other, line, place) : band(other, edge, line, place)) ?? []
  return other.box.width && other.box.height ? holed(isInner ? edge : other, shared(edge, other), paint, place) : isInner ? holed(edge, undefined, paint, place) : []
}

/** The shadows of a box. `carried` is the one that its shape throws by itself. `soft` says that a picture has to show them. */
export interface Shadows { readonly carried?: Shade | undefined; readonly forms: readonly Form[]; readonly soft: boolean }
/** The first one of a style lies on top. A shape throws one, and what lies above that is drawn where it has no blur. */
export function shadowsOf(all: readonly Shade[], edge: Area, isInner: boolean, carries: (shade: Shade) => boolean, place: Place): Shadows {
  // One that shrinks to nothing is none, and those of one colour look the same in any order.
  const told = all.filter(({ grown: by }) => isInner || Math.min(edge.box.width, edge.box.height) + 2 * by > 0), first = told.findIndex(shade => shade.blur), blurred = told[first], shades = blurred && told.slice(first).every(shade => shade.paint.colour === blurred.paint.colour) ? [...told.filter(shade => shade !== blurred), blurred] : told
  const last = shades.at(-1), carried = last && (last.right || last.down || last.blur) && carries(last) ? last : undefined, drawn = carried ? shades.slice(0, -1) : shades, soft = drawn.some(shade => shade.blur)
  return soft ? { forms: [], soft } : { carried, soft, forms: drawn.toReversed().flatMap(shade => sharp(shade, edge, isInner, place)) }
}
