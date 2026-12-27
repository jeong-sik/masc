// Boxes as they are styled, and what is left of them where a box around them
// hides whatever stands out of it.
import type { Region } from '../../eyes/look.ts'
import { termsOf } from '../../syntax.ts'
import { type Area, areaIn, boundsOf, cutTo, edgesOf, type Four, four, inside, type Point, pointsOf, rounded, type Round, SHARP, surface } from './areas.ts'
import { type Matrix, SAME, times } from './place.ts'
import { type Laid, px, wayOf } from './read.ts'
import { lengthOf, unitsIn } from './values.ts'

export const SIDES = ['top', 'right', 'bottom', 'left'] as const, CORNERS = ['top-left', 'top-right', 'bottom-right', 'bottom-left'] as const
/** A border that is not there can still be told with a width. */
export const bordersOf = (one: Laid): Four<number> => four(i => (/^(none|hidden)$/.test(one.style(`border-${SIDES[i]}-style`)) ? 0 : px(one, `border-${SIDES[i]}-width`)))

/** The border box of something, or this part of it. */
export function areaOf(one: Laid, box: Region = one.box): Area {
  return rounded(box, four((i): Round => {
    const says = one.style(`border-${CORNERS[i]}-radius`), [first, second = first] = termsOf(says), across = lengthOf(first, unitsIn(box.width, one.zoom)), down = lengthOf(second, unitsIn(box.height, one.zoom))
    if (across === undefined || down === undefined) throw new Error(`nobody can say how round a corner of ${says} is`)
    return [across, down]
  }))
}

const back = ([a, b, c, d, e, f]: Matrix): Matrix => { const all = a * d - b * c; return [d / all, -b / all, -c / all, a / all, (c * f - d * e) / all, (b * e - a * f) / all] }
const moved = ([a, b, c, d, e, f]: Matrix) => ([x, y]: Point): Point => [a * x + c * y + e, b * x + d * y + f]

/** What is placed in it by what is around it, and not by what it stands in: https://www.w3.org/TR/css-position-3/#def-cb. */
const holdsFixed = (one: Laid) => one.turn !== undefined || one.askew || one.style('filter') !== 'none' || one.style('backdrop-filter') !== 'none' || /paint|layout|strict|content/.test(one.style('contain')) || /transform|filter|perspective/.test(one.style('will-change'))
/** Whether a box hides what stands out of it on this axis. What a page as a whole hides ends at the edge of the sheet. A drawing hides it wherever it stands. */
const hides = (one: Laid, axis: 'x' | 'y') => !/^(html|body)$/.test(one.name) && (one.style('display') !== 'inline' || one.name === 'svg') && (one.style(`overflow-${axis}`) !== 'visible' || /paint|strict|content/.test(one.style('contain')))

/** What hides whatever stands out of it, from the inside out, each with the way to it from where `one` lies. */
function* windowsOf(one: Laid): Generator<{ readonly window: Laid; readonly way: Matrix }> {
  // Words have the style of what they stand in, and stay there.
  let way = one.turn ?? SAME, held = one.name.startsWith('#') ? 'static' : one.style('position')
  for (let up = one.parent; up; up = up.parent) {
    // What is placed goes past all that it is not placed in.
    if (held === 'fixed' ? holdsFixed(up) : held !== 'absolute' || holdsFixed(up) || up.style('position') !== 'static') {
      if (hides(up, 'x') || hides(up, 'y')) yield { window: up, way }
      held = up.style('position')
    }
    if (up.turn) way = times(way, up.turn)
  }
}

/** Where a box hides what stands out of it. An edge at that of the sheet, or beyond it, hides nothing that the edge of the slide does not. */
function opened(window: Laid, sheet: Region): Area {
  const NEAR = 0.5, FAR = 1e5, area = inside(areaOf(window), bordersOf(window)), { box, corners: [p, q, r, s] } = area, [a, b, c, d, e, f] = wayOf(window), isEven = !b && !c && a > 0 && d > 0, wide = !hides(window, 'x'), high = !hides(window, 'y')
  const top = high || (isEven && d * box.y + f <= sheet.y + NEAR), right = wide || (isEven && a * (box.x + box.width) + e >= sheet.x + sheet.width - NEAR), bottom = high || (isEven && d * (box.y + box.height) + f >= sheet.y + sheet.height - NEAR), left = wide || (isEven && a * box.x + e <= sheet.x + NEAR), more = (is: boolean) => (is ? -FAR : 0)
  return { ...inside(area, [more(top), more(right), more(bottom), more(left)]), corners: [top || left ? SHARP : p, top || right ? SHARP : q, bottom || right ? SHARP : r, bottom || left ? SHARP : s] }
}

/**
 * What of an area at `one` is seen. It is the same area where nothing hides a
 * part of it, and there is none where all of it is hidden, or off the sheet.
 */
export function seenOf(one: Laid, area: Area, sheet: Region): Area | undefined {
  const UNSEEN = 0.5, there = wayOf(one)
  // What is made as small as nothing is seen by nobody, and has no way back.
  if (there[0] * there[3] === there[1] * there[2]) return undefined
  let points = pointsOf(area), isCut = false
  for (const { window, way } of windowsOf(one)) {
    // A mirror turns the way around it.
    const open = pointsOf(opened(window, sheet)).map(moved(back(way))), edges = edgesOf(surface(open) < 0 ? open.toReversed() : open)
    if (points.every(point => edges.every(edge => edge(point) >= -UNSEEN))) continue
    points = cutTo(points, edges)
    isCut = true
    if (!points.length) return undefined
  }
  const { x, y, width, height } = boundsOf(points.map(moved(there)))
  if (x >= sheet.x + sheet.width || y >= sheet.y + sheet.height || x + width <= sheet.x || y + height <= sheet.y) return undefined
  return isCut ? areaIn(points) : area
}
