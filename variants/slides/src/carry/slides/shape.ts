// Writes a shape, in the order of elements that DrawingML asks for
// (ECMA-376-1, 20.1.2.2 and 20.1.9).
import type { Area, Four, Point, Round } from './areas.ts'
import type { Shade } from './forms.ts'
import { called, linkOf } from './looks.ts'
import { fillXml, lineXml, type Paper, WHOLE } from './paints.ts'
import { degreesOf, emu, growth, placed, sixtieths } from './place.ts'
import type { Shape } from './shapes.ts'
import { paint } from './theme.ts'
import { tag, type Xml } from './xml.ts'

/** One that is grown is told as a share of its shape, from the middle. Its shape is as much larger across as it is down. */
function shadeXml({ paint: colour, right, down, blur, grown: by }: Shade, { width, height }: Area['box'], { theme, unit }: Paper, grown: number): Xml {
  const share = (long: number) => (by ? Math.round(((long + 2 * by) / long) * WHOLE) : undefined)
  return tag('a:effectLst', {}, tag('a:outerShdw', { blurRad: emu(blur * grown, unit), dist: emu(Math.hypot(right, down) * grown, unit), dir: sixtieths(degreesOf(right, down)), sx: share(width), sy: share(height), algn: 'ctr', rotWithShape: 1 }, paint(theme, colour)))
}

const QUARTER = 90
/** The steps along the outline of an area, seen from a point. What is left clear goes the other way round, so that every program leaves it clear. */
function stepsOf({ box, corners, points }: Area, from: Point, isHole: boolean, unit: number): readonly Xml[] {
  const at = (x: number, y: number) => tag('a:pt', { x: emu(box.x - from[0] + x, unit), y: emu(box.y - from[1] + y, unit) }), step = (i: number, x: number, y: number) => tag(i ? 'a:lnTo' : 'a:moveTo', {}, at(x, y))
  if (points) return [...(isHole ? points.toReversed() : points).map(([x, y], i) => step(i, x - box.x, y - box.y)), tag('a:close')]
  const { width, height } = box, [a, b, c, d] = corners
  // Where each corner begins and ends, clockwise, and at which angle of its ellipse it begins.
  const turns: Four<readonly [from: Point, to: Point, round: Round, begin: number]> = [
    [[0, a[1]], [a[0], 0], a, 180], [[width - b[0], 0], [width, b[1]], b, 270], [[width, height - c[1]], [width - c[0], height], c, 0], [[d[0], height], [0, height - d[1]], d, QUARTER],
  ]
  const steps = (isHole ? turns.toReversed() : turns).flatMap(([begins, ends, [across, down], angle], i) => [
    step(i, ...(isHole ? ends : begins)), ...(across ? [tag('a:arcTo', { wR: emu(across, unit), hR: emu(down, unit), stAng: sixtieths(isHole ? angle + QUARTER : angle), swAng: (isHole ? -1 : 1) * sixtieths(QUARTER) })] : []),
  ])
  return [...steps, tag('a:close')]
}
/** An outline of its own, for corners that are not alike and for what has a hole. */
function pathXml(area: Area, hole: Area | undefined, unit: number): Xml {
  const { x, y, width, height } = area.box, steps = [...stepsOf(area, [x, y], false, unit), ...(hole ? stepsOf(hole, [x, y], true, unit) : [])]
  return tag('a:custGeom', {}, tag('a:avLst'), tag('a:gdLst'), tag('a:ahLst'), tag('a:cxnLst'), tag('a:rect', { l: 0, t: 0, r: 'r', b: 'b' }), tag('a:pathLst', {}, tag('a:path', { w: emu(width, unit), h: emu(height, unit) }, ...steps)))
}
/** The form of a box, as one that the program knows by name where there is one. */
export function formXml(area: Area, hole: Area | undefined, unit: number, [across, down]: readonly [number, number]): Xml {
  const NEAR = 0.1, { box, corners, points } = area, width = box.width * across, height = box.height * down, [[r, s]] = corners, wide = r * across, high = s * down, isNear = (a: number, b: number) => Math.abs(a - b) < NEAR
  const named = (prst: string, adj?: number) => tag('a:prstGeom', { prst }, tag('a:avLst', {}, adj === undefined ? undefined : tag('a:gd', { name: 'adj', fmla: `val ${Math.round(adj)}` })))
  if (!width || !height) return named('line')
  if (points || hole || corners.some(([x, y]) => !isNear(x, r) || !isNear(y, s))) return pathXml(area, hole, unit)
  if (!r) return named('rect')
  if (isNear(2 * wide, width) && isNear(2 * high, height)) return named('ellipse')
  return isNear(wide, high) ? named('roundRect', (wide / Math.min(width, height)) * WHOLE) : pathXml(area, hole, unit)
}

export function shapeXml({ of, area, hole, way, fill, line, shade }: Shape, id: number, paper: Paper): Xml {
  const { theme, unit, ties } = paper, { box } = area, grown = growth(way), [wide, tall] = grown, isLine = !box.width || !box.height, link = linkOf(of), [shape, about, kind] = isLine ? ['p:cxnSp', 'p:nvCxnSpPr', 'p:cNvCxnSpPr'] : ['p:sp', 'p:nvSpPr', 'p:cNvSpPr']
  return tag(shape, {}, tag(about, {}, tag('p:cNvPr', { id, name: called(of) }, link === undefined ? undefined : tag('a:hlinkClick', { 'r:id': ties.link(link) })), tag(kind), tag('p:nvPr')),
    tag('p:spPr', {}, placed(box, way, unit), formXml(area, hole, unit, grown), fill ? fillXml(theme, fill) : isLine ? undefined : tag('a:noFill'), line && lineXml(line, paper, box.width ? tall : wide), shade && shadeXml(shade, box, paper, tall)))
}
