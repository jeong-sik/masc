// What a box has by itself, as shapes: its ground, its border and its shadows,
// from the lowest. What no shape can show is left to a picture of that alone.
import type { Region } from '../../eyes/look.ts'
import { parted, termsOf } from '../../syntax.ts'
import { type Area, BEFORE, evenly, type Four, four, grown, inside, SHARP, shared, shifted, square } from './areas.ts'
import { dimmed, type Fill, insetsOf, isOpaque, type Layer, layersOf } from './fills.ts'
import { borderOf, type Form, type Line, type Place, type Shade, shadowsOf } from './forms.ts'
import { called } from './looks.ts'
import type { Frozen, Odd, Tell } from './odd.ts'
import { isEven, type Matrix } from './place.ts'
import { clearOf, type Laid, px, type Read, wayOf } from './read.ts'
import type { Paint } from './theme.ts'
import { listed } from './values.ts'
import { areaOf, bordersOf, seenOf, SIDES } from './windows.ts'

export interface Shape extends Form { readonly kind: 'shape'; readonly of: Laid; readonly way: Matrix }
export type Drawn = Shape | Frozen

/** Forms as shapes of an element, as clear as it is with all that it stands in. */
function shapesOf(one: Laid, forms: readonly Form[]): readonly Shape[] {
  const clear = clearOf(one), way = wayOf(one), dim = (paint: Paint): Paint => ({ ...paint, alpha: paint.alpha * clear })
  return forms.map(({ area, hole, fill, line, shade }) => ({ kind: 'shape', of: one, way, area, hole, fill: fill && dimmed(fill, clear), line: line && { ...line, paint: dim(line.paint) }, shade: shade && { ...shade, paint: dim(shade.paint) } }))
}

/** The shadows of a style that are seen, around its box or in it. */
function shadesOf(one: Laid, isInner: boolean, { paintOf }: Read): readonly Shade[] {
  const words = one.style('box-shadow')
  return parted(termsOf(words), ',').flatMap(terms => {
    const colour = terms.find(term => term.kind === 'call'), [right = 0, down = 0, blur = 0, by = 0] = terms.flatMap(term => (term.kind === 'number' ? [term.value * one.zoom] : [])), paint = colour && paintOf(words.slice(colour.from, colour.to))
    return paint?.alpha && (right || down || blur || by > 0) && terms.some(term => term.kind === 'word' && term.text === 'inset') === isInner ? [{ paint, right, down, blur, grown: by }] : []
  })
}

/** An inline box that is broken by its lines has its left side in the first of them and its right side in the last. One that is broken by columns has its upper side in the first. */
function sidesOf(one: Laid, i: number): Four<boolean> {
  const isFirst = i === 0, isLast = i === one.parts.length - 1, [begins, ends] = one.style('direction') === 'rtl' ? [isLast, isFirst] : [isFirst, isLast]
  return one.style('box-decoration-break') === 'clone' ? four(() => true) : one.style('display') === 'inline' ? [true, ends, true, begins] : [isFirst, true, isLast, true]
}

const placeOf = (one: Laid, sheet: Region): Place => ({ seen: area => seenOf(one, area, sheet), isEven: isEven(wayOf(one)) })
/** Whether nothing under this line is seen. */
const hides = ({ width, look, paint }: Line) => width > 0 && look === 'solid' && paint.alpha === 1

/** What one part of a box has by itself. A box that no line and no column breaks has one. */
function partOf(one: Laid, i: number, read: Read, sheet: Region, tell: Tell): readonly Drawn[] {
  const there = sidesOf(one, i), own = areaOf(one, one.parts[i]), place = placeOf(one, sheet), { seen } = place, isClear = clearOf(one) < 1
  const whole: Area = { box: own.box, corners: four(k => (there[k] && there[BEFORE[k]] ? own.corners[k] : SHARP)) }, left = seen(whole)
  if (!left) return []
  const picture = (part: 'ground' | 'shadow' | 'inner', odd: Odd): Frozen => { tell(odd, called(one)); return { kind: 'picture', of: one, part } }

  const sides = bordersOf(one), lines = four((k): Line => ({ width: there[k] ? sides[k] : 0, look: one.style(`border-${SIDES[k]}-style`), paint: read.paintOf(one.style(`border-${SIDES[k]}-color`)) })), padding = inside(whole, four(k => lines[k].width))
  // Between the cells of a table a line can belong to both, and lies on their edges.
  const isShared = one.style('border-collapse') === 'collapse' && one.style('display') === 'table-cell', frame = borderOf(isShared ? inside(whole, four(k => -lines[k].width / 2)) : whole, lines, place)
  const clips = new Set(listed(one.style('background-clip'))), [clip = ''] = clips, isBroken = one.parts.length > 1 && (one.style('box-shadow') !== 'none' || one.style('background-image') !== 'none')
  if (!frame || isBroken || one.carved || clips.size > 1 || !/^((border|padding|content)-box|text)$/.test(clip) || one.style('border-image-source') !== 'none') return [picture('ground', 'ground')]

  // The ground goes on under a border that hides it, so that is the line of the same shape. What is half clear as a whole would show both there.
  const line = clip !== 'content-box' && !isClear && lines.every(hides) && frame.length === 1 ? frame[0]?.line : undefined, inset = insetsOf(one, clip)
  const ends = four(k => (!there[k] ? 0 : isClear && hides(lines[k]) ? Math.max(inset[k], lines[k].width) : inset[k])), field = line ? frame[0]?.area : seen(inside(whole, ends))
  // What a ground does under a border that hides it, or under a thin one, changes nothing that is seen.
  const THIN = 3, open = field && shared(square(field.box), square(inside(whole, four(k => (hides(lines[k]) || lines[k].width <= THIN ? Math.max(ends[k], lines[k].width) : ends[k]))).box)), layers = !field || !open || clip === 'text' || one === read.behind ? [] : layersOf(one, one, field.box, open.box, sheet, read)
  if (!layers) return [picture('ground', 'ground')]

  const [lowest] = layers, isOne = line !== undefined && layers.length === 1 && !lowest?.box, isCaster = left === whole && !isClear && place.isEven && lowest !== undefined && !lowest.box && isOpaque(lowest.fill) && (isOne || ends.every(n => !n))
  const carries = ({ blur, grown: by, right, down }: Shade) => { const reach = shifted(inside(whole, evenly(-blur - by)), right, down); return isCaster && (blur > 0 || !by) && seen(reach) === reach }
  const outer = shadowsOf(shadesOf(one, false, read), whole, false, carries, place), inner = shadowsOf(shadesOf(one, true, read), padding, true, () => false, place)
  if (outer.carried?.blur) tell('softened', called(one))
  if (frame.some(form => /^d/.test(form.line?.look ?? ''))) tell('dashed', called(one))
  const grounds = layers.flatMap(({ fill, box }, k): Form[] => { const area = field && box ? shared(field, square(box)) : field; return area ? [{ area, fill, line: isOne ? line : undefined, shade: k ? undefined : outer.carried }] : [] })
  return [
    ...(outer.soft ? [picture('shadow', 'shadow')] : []), ...shapesOf(one, grounds),
    ...(inner.soft ? [picture('inner', 'shadow')] : []), ...shapesOf(one, [...inner.forms, ...(isOne ? [] : frame), ...outer.forms]),
  ]
}

/** Whether a style gives a box something to show. */
const isBare = (one: Laid) => one.style('background-image') === 'none' && one.style('background-color') === 'rgba(0, 0, 0, 0)' && one.style('box-shadow') === 'none' && one.style('border-image-source') === 'none' && bordersOf(one).every(n => !n)
export const groundOf = (one: Laid, read: Read, sheet: Region, tell: Tell): readonly Drawn[] => (isBare(one) || !(one.box.width || one.box.height) ? [] : one.parts.flatMap((_, i) => partOf(one, i, read, sheet, tell)))

/** The line around something that lies outside of its border and takes no room. It goes around the lines of an inline box as one, and no box has that form. */
export function outlineOf(one: Laid, { paintOf }: Read, sheet: Region, tell: Tell): readonly Drawn[] {
  const width = px(one, 'outline-width'), away = px(one, 'outline-offset') + width, own = areaOf(one), whole = away < 0 ? inside(own, evenly(-away)) : grown(own, away), line = { width, look: one.style('outline-style').replace('auto', 'solid'), paint: paintOf(one.style('outline-color')) }
  const forms = one.parts.length > 1 ? undefined : borderOf(whole, four(() => line), placeOf(one, sheet))
  if (!forms) tell('ground', called(one))
  return forms ? shapesOf(one, forms) : [{ kind: 'picture', of: one, part: 'outline' }]
}

/** What lies behind all of a page. The root places it, whoever says it, and it goes on over all of the sheet. There is none for what is no fill. */
export function pageGround(read: Read, sheet: Region): Fill | undefined {
  const { behind, root, canvas } = read, layers: readonly Layer[] = (behind ? layersOf(behind, root, sheet, sheet, sheet, read, canvas) : [{ fill: { kind: 'plain', paint: canvas } }]) ?? [], [first] = layers
  return layers.length === 1 && !first?.box ? first?.fill : undefined
}
