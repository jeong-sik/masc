// The room that something takes and what it keeps free, as links of a modifier,
// and what can be seen of that.
import { call, fine, number } from '../code.ts'
import { canBreak, isBroken, isShared } from '../rows.ts'
import { type Across, NARROWEST, type Node, type Part, type Sides, type Stack } from '../screen.ts'
import { begins, isChoice, isEmpty, isFill, isHighSeen, isOutlined, kidsOf, leastOf } from '../seen.ts'
import { dp, type Links } from './code.ts'

/** The width and the height that there is for something on this frame, and the width on the narrowest phone. */
export interface Room { readonly w: number; readonly least: number; readonly h?: number }
/** Where something stands. `hugs` is a column or a box that has no height to give away. The outside of a component is on its `own`: nobody knows what that stands in. `alone` is a box in the place of a column that has one thing in it. */
export interface Place { readonly in: 'column' | 'flex column' | 'row' | 'flex' | 'grid' | 'box' | 'free' | 'own'; readonly across: Across; readonly hugs: boolean; readonly alone?: true; readonly room?: Room }
/** What there is inside of something. The narrowest phone is as wide as this frame times `narrow`. */
export const roomIn = ({ at, pad, width, height }: Node, narrow: number): Pick<Place, 'room'> => (at ? { room: { w: at.w - pad.left - pad.right, least: at.w * (width.is === 'fixed' ? 1 : narrow) - pad.left - pad.right, ...(height.is === 'fixed' ? { h: at.h - pad.top - pad.bottom } : {}) } } : {})

/** In a column whose things begin at one side it is not seen whether this is as wide as the column, so nothing is said of it. */
export function isLoose(node: Node, { in: way, across, alone }: Place): boolean {
  const { width, least, most, ratio, self } = node
  if ((way !== 'column' && !alone) || !begins(self ?? across) || width.is !== 'fill' || least.width !== undefined || most.width !== undefined || ratio !== undefined || isOutlined(node)) return false
  // What takes all of it says so by itself.
  return node.is === 'words' ? node.align === 'start' : node.is === 'column' ? begins(node.across) && !isEmpty(node) : node.is === 'row' ? node.along === 'start' && !node.scrolls && !isEmpty(node) : false
}
/** What holds something that is as wide as it can get, and hugs that, would be as wide as it can get as well. */
const isHugging = (node: Node): boolean => node.width.is === 'hug' && !(node.is === 'row' && node.scrolls) && kidsOf(node).some(kid => kid.width.is === 'part' || (isFill(kid.width) && !(node.is === 'column' && isLoose(kid, { in: 'column', across: node.across, hugs: false }))))
/** Things that reach from its top to its bottom, where that is as far as the highest of them. */
const isReached = (node: Node): boolean => node.height.is === 'hug' && (node.is === 'row' ? node.kids.length > 1 && !isShared(node) && node.kids.some(kid => isFill(kid.height) && isHighSeen(kid))
  : node.is === 'column' ? node.least.height !== undefined && node.kids.some(kid => isFill(kid.height) && (node.kids.length > 1 || isHighSeen(kid)))
  : node.is === 'grid' && node.least.height !== undefined)

/** The one that waits until the others of a row have what they ask for, on this frame or on the narrowest phone. The last one does so by itself. */
export function softIn({ kids, gap, at, pad, width }: Stack, frame: number): Node | undefined {
  if (kids.some(kid => isFill(kid.width) || kid.pushes.left || kid.pushes.right)) return undefined
  const room = width.is === 'hug' || !at ? Infinity : at.w * NARROWEST / frame - pad.left - pad.right, taken = kids.reduce((all, kid) => all + (kid.at?.w ?? 0) + kid.apart.left + kid.apart.right, gap * (kids.length - 1))
  const widest = kids.filter(canBreak).toSorted((a, b) => (b.at?.w ?? 0) - (a.at?.w ?? 0)).toSorted((a, b) => Number(isBroken(b)) - Number(isBroken(a)))[0]
  return widest && widest !== kids.at(-1) && (isBroken(widest) || taken > room) ? widest : undefined
}

const NAMES = ['start', 'top', 'end', 'bottom'] as const
const ofSides = ({ top, right, bottom, left }: Sides) => [left, top, right, bottom] as const
/** `.padding(…)`, and for what is below zero the same in the other direction. */
export function paddingOf(sides: Sides): Links {
  const all = ofSides(sides), more = all.map(n => Math.max(0, n)), less = all.map(n => Math.max(0, -n)), [a, b, c, d] = more, named = (some: readonly number[]) => some.map((n, i) => n > 0 && `${NAMES[i]} = ${dp(n)}`)
  const same = a === c && b === d && (a || b) ? (a === b ? [`.padding(${dp(a!)})`] : [`.${call('padding', [a! > 0 && `horizontal = ${dp(a!)}`, b! > 0 && `vertical = ${dp(b!)}`])}`]) : undefined
  return [...(same ?? (more.some(Boolean) ? [`.${call('padding', named(more))}`] : [])), ...(less.some(Boolean) ? [`.${call('closer', named(less))}`] : [])]
}

/** How much of something it takes, which in a component can go with what that is given. */
export const partOf = ({ of, by }: Part): string => (by ? `share(${by.takes}, ${number(by.of)})` : `${fine(of)}f`)
const shareOf = (name: 'Width' | 'Height', part: Part, apart: number): string => {
  // What it keeps free around it is taken from the room before it takes its part.
  const { of, and = 0, by } = part, more = by ? and : and + of * apart, all = [Math.abs(more) >= 0.05 && dp(more), by && apart !== 0 && `${dp(apart)} * ${partOf(part)}`].filter(one => one !== false && one !== undefined)
  return all.length ? `.part${name}(${partOf(part)}, and = ${all.join(' + ')})` : `.fillMax${name}(${partOf(part)})`
}
/** A size within the limits that it has. */
export const heldTo = ({ least, most }: Node, name: 'width' | 'height', px: number): number => Math.min(Math.max(px, least[name] ?? 0), most[name] ?? Infinity)
/** The room that it takes, once what it keeps free around it is off. What stands freely is told that where it is told its place. */
export function sizesOf(node: Node, place: Place): Links {
  const { width, height, most, ratio, apart, at } = node, { in: way, hugs, room } = place, isFree = way === 'free', least = leastOf(node)
  const bounds = (name: 'width' | 'height'): Links => (!least[name] && most[name] === undefined ? [] : [`.${call(`${name}In`, [least[name] ? `min = ${dp(least[name])}` : undefined, most[name] !== undefined && `max = ${dp(most[name])}`])}`])
  // A field has no width of its own that anybody would want.
  const across = width.is === 'fixed' && !(way === 'flex' && width.gives) ? heldTo(node, 'width', width.px) : width.is === 'hug' && node.is === 'field' && !isChoice(node) && at ? at.w : undefined, down = height.is === 'fixed' ? heldTo(node, 'height', height.px) : undefined
  const isWide = isFill(width) && way !== 'row' && way !== 'flex' && !isFree && !isLoose(node, place)
  const isHigh = isFill(height) && way !== 'flex' && !isFree && (way === 'column' || way === 'flex column' ? false : way === 'box' ? !hugs : isHighSeen(node))
  const w: Links = across !== undefined ? [`.width(${dp(across)})`] : [...bounds('width'), ...(isWide ? ['.fillMaxWidth()'] : width.is === 'part' && way !== 'flex' && !isFree ? [shareOf('Width', width, apart.left + apart.right)] : isHugging(node) ? ['.width(IntrinsicSize.Max)'] : [])]
  const h: Links = down !== undefined ? [`.height(${dp(down)})`] : [...bounds('height'), ...(isHigh ? ['.fillMaxHeight()'] : height.is === 'part' && !isFree ? [shareOf('Height', height, apart.top + apart.bottom)] : isReached(node) ? ['.height(IntrinsicSize.Min)'] : [])]
  // Compose makes something smaller where there is less room than it asks for, and a browser lets it stick out. What its margins send out of its room does so on every phone.
  const isOver = way !== 'flex' && room && ((across !== undefined && across > (apart.left < 0 || apart.right < 0 ? room.least : room.w) - apart.left - apart.right + 0.5) || (down !== undefined && room.h !== undefined && down > room.h - apart.top - apart.bottom + 0.5))
  const both = isOver ? [`.${call('whole', [across !== undefined && `width = ${dp(across)}`, down !== undefined && `height = ${dp(down)}`])}`, ...(across === undefined ? w : []), ...(down === undefined ? h : [])] : across !== undefined && down !== undefined ? [`.size(${across === down ? dp(across) : `${dp(across)}, ${dp(down)}`})`] : isWide && isHigh && w.length === 1 && h.length === 1 ? ['.fillMaxSize()'] : [...w, ...h]
  return [...both, ...(ratio === undefined ? [] : [`.aspectRatio(${fine(ratio)}f)`])]
}
