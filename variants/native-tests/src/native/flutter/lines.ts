// Rows, in the way that Flutter has for each of them. Its Row asks one thing
// after the other how wide it is. What gives way to each other, or stands in
// ways of its own, is in a Line, which goes with every design.
import { number } from '../code.ts'
import { endOf } from '../ends.ts'
import { baseOf, isShared } from '../rows.ts'
import type { Across, Along, Node, Stack } from '../screen.ts'
import { hasLine, isFill, isHighSeen } from '../seen.ts'
import { type Dart, made, px } from './code.ts'
import { isCrowded, partOf, type Sits } from './room.ts'

export const ALONG: Readonly<Record<Along, string>> = { start: 'start', center: 'center', end: 'end', between: 'spaceBetween', around: 'spaceAround', evenly: 'spaceEvenly' }
const sitOf = (at: Across): Sits => (at === 'baseline' ? at : endOf(at))
/** How all of a row stand across it, where they do so in one way. One that is as high as the row stands in any. */
export function sitsIn({ kids, across }: Stack): Sits | undefined {
  const [first = 'start', second] = new Set(kids.filter(kid => !isFill(kid.height)).map(kid => sitOf(kid.self ?? across)))
  return second === undefined ? first : undefined
}

const hasSlot = ({ kids }: Stack): boolean => kids.some(kid => kid.is === 'slot')
/** `least` is the room that it has on the narrowest phone. */
export function needsLine(row: Stack, least: number): boolean {
  if (row.scrolls) return false
  const sits = sitsIn(row)
  // What has no words has no line either, and a Row would set it at the top. What a component is given can be several things, and nobody knows whether they have to give way.
  return hasSlot(row) || isShared(row) || isCrowded(row, least) || sits === undefined || (sits === 'baseline' && row.kids.some(kid => !hasLine(kid)))
}
/** Whether its things only go on in the next line, as they do in the Wrap of Flutter. */
export const isWrap = (row: Stack): boolean => {
  const sits = sitsIn(row)
  return row.wraps !== undefined && !hasSlot(row) && sits !== undefined && sits !== 'baseline' && row.kids.every(({ width, height, pushes, ...kid }) => width.is !== 'part' && !isFill(width) && !(width.is === 'fixed' && width.gives) && !pushes.left && !pushes.right && !(isFill(height) && isHighSeen({ ...kid, width, height, pushes } as Node)))
}

/** How one thing stands in a line. As high as that is only what shows it. */
export const lineSit = (kid: Node, across: Across): Sits => (isFill(kid.height) ? (isHighSeen(kid) ? 'stretch' : 'start') : sitOf(kid.self ?? across))
/** How most of them do, which the line says for them. */
export function usualIn({ kids, across }: Stack): Sits {
  const all = Map.groupBy(kids.map(kid => lineSit(kid, across)), one => one)
  return [...all].toSorted(([, a], [, b]) => b.length - a.length)[0]?.[0] ?? 'start'
}
/** What it is in the line around it: its share of what is left, and what it has before that. */
export function flexed(node: Node, sits: Sits, usual: Sits, nameOf: (taken: string) => string, child: Dart): Dart {
  const { width, apart } = node, beside = apart.left + apart.right, base = isFill(width) ? baseOf(node) : width.is === 'part' ? { ...width, and: (width.and ?? 0) + beside } : width.is === 'fixed' && width.gives ? width.px + beside : 'content'
  const given = {
    grow: isFill(width) && width.share !== 0 && number(width.share), from: typeof base === 'number' && px(base),
    ...(typeof base === 'object' ? { part: partOf(base, nameOf), more: (base.and ?? 0) !== 0 && px(base.and!) } : {}), across: sits !== usual && `CrossAxisAlignment.${sits}`,
  }
  return Object.values(given).some(Boolean) ? made('Flexed', { ...given, child }) : child
}
