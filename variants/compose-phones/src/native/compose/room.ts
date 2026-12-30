// The room that something takes and what it keeps free, as links of a modifier,
// and what can be seen of that.
import { call, fine } from '../code.ts'
import { type Across, isBare, NARROWEST, type Node, type Part, type Sides, type Size, type Stack, type Words } from '../screen.ts'
import { dp, type Links } from './code.ts'

/** The width and the height that there is for something on this frame, and the width on the narrowest phone. */
export interface Room { readonly w: number; readonly least: number; readonly h?: number }
/** Where something stands. `hugs` is a column or a box that has no height to give away. */
export interface Place { readonly in: 'column' | 'flex column' | 'row' | 'flex' | 'grid' | 'box' | 'free'; readonly across: Across; readonly hugs: boolean; readonly room?: Room }
/** What there is inside of something. The narrowest phone is as wide as this frame times `narrow`. */
export const roomIn = ({ at, pad, width, height }: Node, narrow: number): Pick<Place, 'room'> => (at ? { room: { w: at.w - pad.left - pad.right, least: at.w * (width.is === 'fixed' ? 1 : narrow) - pad.left - pad.right, ...(height.is === 'fixed' ? { h: at.h - pad.top - pad.bottom } : {}) } } : {})

export const isFill = (size: Size): size is Extract<Size, { is: 'fill' }> => size.is === 'fill'
export const kidsOf = (node: Node): readonly Node[] => (node.is === 'row' || node.is === 'column' ? node.kids : node.is === 'grid' ? node.cells.map(cell => cell.node) : [])
export const isEmpty = (node: Node): boolean => (node.is === 'row' || node.is === 'column' || node.is === 'grid') && !kidsOf(node).length
export const isPressed = ({ means }: Node): boolean => means.button === true || means.link !== undefined
/** It has words that took more than one line, so its width was not its own to choose. */
export const isBroken = (node: Node): boolean => (node.is === 'words' ? node.rows > 1 && !node.straight : node.width.is !== 'fixed' && kidsOf(node).some(isBroken))
const hasBreak = (node: Words): boolean => !node.straight && /\s/.test(node.runs.map(run => run.text).join('').trim())
const canBreak = (node: Node): boolean => (node.is === 'words' ? hasBreak(node) : node.width.is !== 'fixed' && kidsOf(node).some(canBreak))

/** Whether anybody sees how high it is, where that is more than what it holds takes. */
export function isHighSeen(node: Node): boolean {
  if (!isBare(node.look) || node.over.length || node.under.length || isPressed(node)) return true
  switch (node.is) {
    case 'words': return node.down !== undefined
    case 'column': return node.along !== 'start' || node.kids.some(kid => kid.pushes.top || kid.pushes.bottom || (isFill(kid.height) && isHighSeen(kid)))
    case 'row': return node.kids.some(kid => { const at = kid.self ?? node.across; return at === 'center' || at === 'end' || (isFill(kid.height) && isHighSeen(kid)) })
    case 'grid': case 'picture': case 'drawing': case 'field': return true
  }
}
/** In a column whose things begin at one side it is not seen whether this is as wide as the column, so nothing is said of it. */
export function isLoose(node: Node, { in: way, across }: Place): boolean {
  const { width, least, most, look, over, under, ratio, self } = node, begins = (at: Across) => at === 'start' || at === 'stretch'
  if (way !== 'column' || !begins(self ?? across) || width.is !== 'fill' || least.width !== undefined || most.width !== undefined || ratio !== undefined || !isBare(look) || over.length || under.length || isPressed(node)) return false
  // What takes all of it says so by itself.
  return node.is === 'words' ? node.align === 'start' : node.is === 'column' ? begins(node.across) && !isEmpty(node) : node.is === 'row' ? node.along === 'start' && !node.scrolls && !isEmpty(node) : false
}
/** What holds something that is as wide as it can get, and hugs that, would be as wide as it can get as well. */
const isHugging = (node: Node): boolean => node.width.is === 'hug' && !(node.is === 'row' && node.scrolls) && kidsOf(node).some(kid => kid.width.is === 'part' || (isFill(kid.width) && !(node.is === 'column' && isLoose(kid, { in: 'column', across: node.across, hugs: false }))))
/** Things that reach from its top to its bottom, where that is as far as the highest of them. */
const isReached = (node: Node): boolean => node.height.is === 'hug' && (node.is === 'row' ? node.kids.length > 1 && !isShared(node) && node.kids.some(kid => isFill(kid.height) && isHighSeen(kid))
  : node.is === 'column' ? node.least.height !== undefined && node.kids.some(kid => isFill(kid.height) && (node.kids.length > 1 || isHighSeen(kid)))
  : node.is === 'grid' && node.least.height !== undefined)

/** Things above each other that share what is left of a height, some of them on top of what they need. In a Column they would all be as high as each other. */
export const isHeaped = ({ is, kids }: Stack): boolean => { const all = kids.flatMap(kid => (isFill(kid.height) ? [kid.height.from] : [])); return is === 'column' && all.length > 1 && all.includes('content') }

/** What it has before the room is shared. */
export const baseOf = ({ width, pad, apart }: Node): 'content' | number | Part => { const from = isFill(width) ? width.from ?? 0 : 0, beside = apart.left + apart.right; return typeof from === 'number' ? Math.max(from, pad.left + pad.right) + beside : from }
/** A Row asks one after the other what it takes, and shares what is left. In a browser things give way to each other, which only a FlexBox does as well. */
export function isShared({ kids, wraps, along, gap }: Stack): boolean {
  const grow = kids.flatMap(kid => (isFill(kid.width) ? [{ share: kid.width.share, base: baseOf(kid) }] : [])), [first] = grow, broken = kids.filter(kid => !isFill(kid.width) && isBroken(kid)).length, pushed = kids.some(({ pushes }) => pushes.left || pushes.right)
  const isEven = grow.every(one => typeof one.base === 'number' && one.base === first!.base && (one.share === first!.share || !one.base))
  return wraps !== undefined || (gap > 0 && (along === 'around' || along === 'evenly')) || kids.some(kid => kid.width.is === 'part' || (kid.width.is === 'fixed' && kid.width.gives)) || (grow.length > 1 && !isEven) || broken > 1 || (broken > 0 && (grow.length > 0 || pushed))
}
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

const shareOf = (name: 'Width' | 'Height', { of, and = 0 }: Part, apart: number): string => {
  // What it keeps free around it is taken from the room before it takes its part.
  const more = and + of * apart
  return Math.abs(more) < 0.05 ? `.fillMax${name}(${fine(of)}f)` : `.part${name}(${fine(of)}f, and = ${dp(more)})`
}
/** A size within the limits that it has. */
export const heldTo = ({ least, most }: Node, name: 'width' | 'height', px: number): number => Math.min(Math.max(px, least[name] ?? 0), most[name] ?? Infinity)
/** The room that it takes, once what it keeps free around it is off. What stands freely is told that where it is told its place. */
export function sizesOf(node: Node, place: Place): Links {
  const { width, height, least, most, ratio, apart, at } = node, { in: way, hugs, room } = place, isFree = way === 'free'
  const bounds = (name: 'width' | 'height'): Links => (least[name] === undefined && most[name] === undefined ? [] : [`.${call(`${name}In`, [least[name] !== undefined && `min = ${dp(least[name])}`, most[name] !== undefined && `max = ${dp(most[name])}`])}`])
  // A field has no width of its own that anybody would want.
  const across = width.is === 'fixed' && !(way === 'flex' && width.gives) ? heldTo(node, 'width', width.px) : width.is === 'hug' && node.is === 'field' && at ? at.w : undefined, down = height.is === 'fixed' ? heldTo(node, 'height', height.px) : undefined
  const isWide = isFill(width) && way !== 'row' && way !== 'flex' && !isFree && !isLoose(node, place)
  const isHigh = isFill(height) && way !== 'flex' && !isFree && (way === 'column' || way === 'flex column' ? false : way === 'box' ? !hugs : isHighSeen(node))
  const w: Links = across !== undefined ? [`.width(${dp(across)})`] : [...bounds('width'), ...(isWide ? ['.fillMaxWidth()'] : width.is === 'part' && way !== 'flex' && !isFree ? [shareOf('Width', width, apart.left + apart.right)] : isHugging(node) ? ['.width(IntrinsicSize.Max)'] : [])]
  const h: Links = down !== undefined ? [`.height(${dp(down)})`] : [...bounds('height'), ...(isHigh ? ['.fillMaxHeight()'] : height.is === 'part' && !isFree ? [shareOf('Height', height, apart.top + apart.bottom)] : isReached(node) ? ['.height(IntrinsicSize.Min)'] : [])]
  // Compose makes something smaller where there is less room than it asks for, and a browser lets it stick out. What its margins send out of its room does so on every phone.
  const isOver = way !== 'flex' && room && ((across !== undefined && across > (apart.left < 0 || apart.right < 0 ? room.least : room.w) - apart.left - apart.right + 0.5) || (down !== undefined && room.h !== undefined && down > room.h - apart.top - apart.bottom + 0.5))
  const both = isOver ? [`.${call('whole', [across !== undefined && `width = ${dp(across)}`, down !== undefined && `height = ${dp(down)}`])}`, ...(across === undefined ? w : []), ...(down === undefined ? h : [])] : across !== undefined && down !== undefined ? [`.size(${across === down ? dp(across) : `${dp(across)}, ${dp(down)}`})`] : isWide && isHigh && w.length === 1 && h.length === 1 ? ['.fillMaxSize()'] : [...w, ...h]
  return [...both, ...(ratio === undefined ? [] : [`.aspectRatio(${fine(ratio)}f)`])]
}
