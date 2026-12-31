// What goes with the width of the screen in a way that no row, column or share
// says. The tree has it as it came out at one width, so the page is laid out at
// others as well, to tell of what is different there.
import type { LayoutBox, Style } from '../eyes/layout.ts'
import { gradientOf } from './grounds.ts'
import { listed, px } from './styles.ts'
import { isWords } from './words.ts'

/** The narrowest and the widest phones that many people have, in CSS px. */
export const OTHER_WIDTHS = [360, 440] as const

const hasWords = ({ kids, attributes }: LayoutBox): boolean => attributes['value'] !== undefined || kids.some(kid => isWords(kid) && kid.text.trim() !== '')
const columnsOf = (style: Style): number => (style['grid-template-columns'] ?? '').replace(/\[[^\]]*\]/g, '').split(/\s+/).filter(Boolean).length
const differs = (...of: readonly string[]) => (one: Style, other: Style): boolean => of.some(property => one[property] !== other[property])
/** Where the colours of its gradients stand, as shares of it. */
const stopsOf = (style: Style): readonly number[] => listed(style['background-image'] ?? '').flatMap(image => { const paint = gradientOf(image, { w: px(style['width']), h: px(style['height']) }); return paint && 'stops' in paint ? paint.stops.map(stop => stop.at) : [] })
const NEAR = 0.002
const KINDS: readonly { readonly what: string; readonly differs: (one: Style, other: Style) => boolean; readonly among?: (box: LayoutBox) => boolean }[] = [
  { what: 'letters whose size goes with the width of the screen', differs: differs('font-size'), among: hasWords },
  { what: 'room that goes with the width of the screen', differs: differs('padding-top', 'padding-right', 'padding-bottom', 'padding-left', 'row-gap', 'column-gap') },
  { what: 'an order that is another one on a narrower or a wider screen', differs: (one, other) => differs('display', 'flex-direction')(one, other) || columnsOf(one) !== columnsOf(other) },
  { what: 'a gradient that has a colour so many px from its end', differs: (one, other) => { const there = stopsOf(other); return stopsOf(one).some((at, i) => Math.abs(at - (there[i] ?? at)) > NEAR) }, among: ({ style }) => style['background-size'] === undefined },
]

export const boxesIn = (box: LayoutBox): readonly LayoutBox[] => [box, ...box.kids.flatMap(kid => (isWords(kid) ? [] : boxesIn(kid)))]
/** `others` is the same page at other widths. */
export function goingWithWidth(page: LayoutBox, others: readonly LayoutBox[]): readonly { readonly box: LayoutBox; readonly what: string }[] {
  const there = others.map(other => new Map(boxesIn(other).map(({ mark, style }) => [mark, style])))
  return boxesIn(page).filter(({ mark }) => mark !== undefined).flatMap(box => KINDS.filter(kind => (kind.among?.(box) ?? true) && there.some(styles => { const style = styles.get(box.mark); return style !== undefined && kind.differs(box.style, style) })).map(({ what }) => ({ box, what })))
}
