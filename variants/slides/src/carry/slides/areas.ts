// Boxes with their corners, and what two of them have in common. Corners are
// told clockwise from the upper left one, and sides from the upper one, so each
// side begins at the corner that has its number.
import type { Region } from '../../eyes/look.ts'

export type Side = 0 | 1 | 2 | 3
export type Four<T> = readonly [T, T, T, T]
export const four = <T>(of: (i: Side) => T): Four<T> => [of(0), of(1), of(2), of(3)]
export const evenly = (n: number): Four<number> => four(() => n)
export const BEFORE: Four<Side> = [3, 0, 1, 2], NEXT: Four<Side> = [1, 2, 3, 0]

/** How round a corner is, across and down. */
export type Round = readonly [across: number, down: number]
export type Point = readonly [x: number, y: number]
/** The points are those of its outline, where no corners say what it looks like. */
export interface Area { readonly box: Region; readonly corners: Four<Round>; readonly points?: readonly Point[] }

export const SHARP: Round = [0, 0]
export const square = (box: Region): Area => ({ box, corners: four(() => SHARP) })
/** Corners that have no room beside each other shrink together: https://www.w3.org/TR/css-backgrounds-3/#corner-overlap. */
export function rounded(box: Region, corners: Four<Round>): Area {
  const { width, height } = box, [a, b, c, d] = corners, room = (long: number, both: number) => (both ? long / both : 1), share = Math.min(1, room(width, a[0] + b[0]), room(width, c[0] + d[0]), room(height, b[1] + c[1]), room(height, d[1] + a[1]))
  return { box, corners: four(i => { const [across, down] = corners[i]; return across && down ? [across * share, down * share] : SHARP }) }
}

/** The same with so much less at each side, or more. A sharp corner stays sharp. */
export function inside({ box: { x, y, width, height }, corners: [a, b, c, d] }: Area, [top, right, bottom, left]: Four<number>): Area {
  const less = ([across, down]: Round, beside: number, above: number): Round => (across > beside && down > above && across && down ? [across - beside, down - above] : SHARP)
  return { box: { x: x + left, y: y + top, width: Math.max(0, width - left - right), height: Math.max(0, height - top - bottom) }, corners: [less(a, left, top), less(b, right, top), less(c, right, bottom), less(d, left, bottom)] }
}
/** The same with so much more all around, as a shadow has it. Corners that are less round than that stay nearly sharp: https://drafts.csswg.org/css-backgrounds-3/#corner-shaping. */
export function grown(area: Area, by: number): Area {
  const { box: { width, height }, corners } = area
  return { box: inside(area, evenly(-by)).box, corners: four(i => {
    const [across, down] = corners[i], covers = 2 * Math.min(across / width, down / height), more = (r: number) => r + by * (r > by || covers > 1 ? 1 : 1 - (1 - r / by) ** 3 * (1 - covers ** 3))
    return across && down ? [more(across), more(down)] : SHARP
  }) }
}
export const shifted = ({ box, corners }: Area, right: number, down: number): Area => ({ box: { ...box, x: box.x + right, y: box.y + down }, corners })

/** A quarter of an ellipse around a point, clockwise. It begins so many quarters after its right. Its lines are never so far from the curve that somebody sees it. */
function quarter(x: number, y: number, [across, down]: Round, begin: number): readonly Point[] {
  const UNSEEN = 0.02, radius = Math.max(across, down), steps = radius > UNSEEN ? Math.ceil(Math.PI / 4 / Math.acos(1 - UNSEEN / radius)) : 0
  return Array.from({ length: steps + 1 }, (_, i) => { const angle = ((begin + i / Math.max(1, steps)) * Math.PI) / 2; return [x + across * Math.cos(angle), y + down * Math.sin(angle)] as const })
}
export const pointsOf = ({ box: { x, y, width, height }, corners: [a, b, c, d], points }: Area): readonly Point[] => points ?? [
  ...quarter(x + a[0], y + a[1], a, 2), ...quarter(x + width - b[0], y + b[1], b, 3), ...quarter(x + width - c[0], y + height - c[1], c, 0), ...quarter(x + d[0], y + height - d[1], d, 1),
]
export const surface = (points: readonly Point[]): number => points.reduce((sum, [x, y], i) => { const [u, v] = points[(i + 1) % points.length] ?? [x, y]; return sum + (x * v - u * y) / 2 }, 0)
export const boundsOf = (points: readonly Point[]): Region => { const xs = points.map(p => p[0]), ys = points.map(p => p[1]), x = Math.min(...xs), y = Math.min(...ys); return { x, y, width: Math.max(...xs) - x, height: Math.max(...ys) - y } }

/** How far a point lies to the right of a way. That is within an outline that goes clockwise. */
export type Edge = (point: Point) => number
const edge = ([x, y]: Point, [u, v]: Point): Edge => { const long = Math.hypot(u - x, v - y) || 1; return ([p, q]) => ((u - x) * (q - y) - (v - y) * (p - x)) / long }
export const edgesOf = (outline: readonly Point[]): readonly Edge[] => outline.map((from, i) => edge(from, outline[(i + 1) % outline.length] ?? from))

/** What of an outline lies within all of these edges: https://doi.org/10.1145/360767.360802. */
export function cutTo(points: readonly Point[], edges: readonly Edge[]): readonly Point[] {
  return edges.reduce<readonly Point[]>((left, of) => left.flatMap((to, i) => {
    const from = left.at(i - 1) ?? to, before = of(from), now = of(to), share = before / (before - now), crossing: Point = [from[0] + (to[0] - from[0]) * share, from[1] + (to[1] - from[1]) * share]
    return before < 0 ? (now < 0 ? [] : [crossing, to]) : now < 0 ? [crossing] : [to]
  }), points)
}

/** The box and the corners that have this outline, if there are any, so that somebody can go on with them. There is nothing for one that nobody sees. */
export function areaIn(points: readonly Point[]): Area | undefined {
  const NEAR = 0.05, AS_LARGE = 0.5, UNSEEN = 0.01, large = surface(points)
  if (large < UNSEEN) return undefined
  const box = boundsOf(points), { x, y, width, height } = box
  /** How far from each end the outline leaves one of the sides. */
  const ends = (of: 0 | 1, at: number, from: number, long: number) => { const on = points.filter(p => Math.abs(p[of] - at) < NEAR).map(p => p[1 - of] ?? 0); return [Math.min(...on) - from, from + long - Math.max(...on)] as const }
  const top = ends(1, y, x, width), right = ends(0, x + width, y, height), bottom = ends(1, y + height, x, width), left = ends(0, x, y, height), round = (across: number, down: number): Round => (across > NEAR && down > NEAR ? [across, down] : SHARP)
  const area: Area = { box, corners: [round(top[0], left[0]), round(top[1], right[0]), round(bottom[1], right[1]), round(bottom[0], left[1])] }
  return Math.abs(surface(pointsOf(area)) - large) < AS_LARGE ? area : { ...area, points }
}
/** What lies in both of two areas that have no corner that points inwards. */
export const shared = (one: Area, other: Area): Area | undefined => areaIn(cutTo(pointsOf(one), edgesOf(pointsOf(other))))

/** A strip along one side of a box, so far from its edge. */
export const stripOf = ({ x, y, width, height }: Region, side: Side, thick: number, from = 0): Region => (side % 2
  ? { x: side === 1 ? x + width - from - thick : x + from, y, width: thick, height } : { x, y: side ? y + height - from - thick : y + from, width, height: thick })

const cornerOf = ({ x, y, width, height }: Region, i: Side): Point => [i === 1 || i === 2 ? x + width : x, i > 1 ? y + height : y]
/**
 * What of an area belongs to one side of the border of `whole`. It meets that of
 * the next side on a line from the corner of the box through that of its padding
 * box: https://www.w3.org/TR/css-backgrounds-3/#corner-transitions.
 */
export function atSide(area: Area, whole: Area, widths: Four<number>, side: Side): Area | undefined {
  const { box, corners } = whole, next = NEXT[side], padding = inside(square(box), widths).box, down = side % 2 ? 0 : 1, deep = Math.max(widths[side], corners[side][down], corners[next][down])
  return areaIn(cutTo(pointsOf(area), [...edgesOf(pointsOf(square(stripOf(box, side, deep)))), edge(cornerOf(padding, side), cornerOf(box, side)), edge(cornerOf(box, next), cornerOf(padding, next))]))
}
