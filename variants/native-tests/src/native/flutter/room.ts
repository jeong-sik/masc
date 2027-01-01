// How large something is, in the way that Flutter asks for it. What holds a
// widget says of each side how long it has to be, how long it can be, or nothing,
// and one that would be as long as it can get where nobody says how long that is
// ends in an error instead of a screen. So every place knows what is said there.
import { fine, number } from '../code.ts'
import { canBreak, isBroken, isShared } from '../rows.ts'
import { type Across, type End, type FieldKind, isStack, type Node, type Part, type Sides, type Stack } from '../screen.ts'
import { begins, isChoice, isEmpty, isFill, isHighSeen, isOutlined, leastOf } from '../seen.ts'
import { type Dart, live, made, px } from './code.ts'

/** A box to tick, or one of several, is as large as a browser draws it. */
export const isTick = (kind: FieldKind): boolean => kind === 'check' || kind === 'one of'
/** What is said to something of a side: exactly so long, no longer than that, or nothing. */
export type Said = 'exactly' | 'at most' | 'nothing'
/** How something stands across its row. */
export type Sits = End | 'stretch' | 'baseline'
/** The width and the height that there is for something on this frame, and the width on the narrowest phone. */
export interface Room { readonly w: number; readonly least: number; readonly h?: number }
/** Where something stands. A `line` is a row whose things give way to each other. The outside of a component is on its `own`: nobody knows what that stands in. */
export interface Place {
  readonly in: 'column' | 'row' | 'line' | 'box' | 'free' | 'own'
  readonly across: Across
  readonly wide: Said
  readonly high: Said
  readonly room?: Room
  /** It is known how long the row or the column is, so what is left of that can be shared. Times this the shares of all that stand there are whole. */
  readonly shares?: number
  /** How most of a line stand across it, which the line says for them. */
  readonly usual?: Sits
}
/** What there is inside of something. The narrowest phone is as wide as this frame times `narrow`. */
export const roomIn = ({ at, pad, width, height }: Node, narrow: number): Pick<Place, 'room'> => (at ? { room: { w: at.w - pad.left - pad.right, least: at.w * (width.is === 'fixed' ? 1 : narrow) - pad.left - pad.right, ...(height.is === 'fixed' ? { h: at.h - pad.top - pad.bottom } : {}) } } : {})

/** Only what holds it says how wide it is. */
const isPlainlyWide = ({ width, most, ratio, pushes }: Node): boolean => isFill(width) && most.width === undefined && ratio === undefined && !pushes.left && !pushes.right
/** All that stands in this column is as wide as the column, and that can be seen. So the column says it once for all of them. */
export const isEven = (column: Stack, wide: Said): boolean => wide !== 'nothing' && column.kids.length > 0 && column.kids.every(kid => kid.is !== 'slot' && isPlainlyWide(kid)) && column.kids.some(kid => !isLoose(kid, { wide: 'at most', across: column.across }))
/** A row of several things takes all of the width by itself, and so does a column of things that are as wide as it is. */
const isLong = (node: Node): boolean => isStack(node) && node.kids.length > 1 && !node.folds && (node.is === 'row' ? node.wraps === undefined && !node.scrolls : isEven(node, 'at most'))
/** It is not seen whether it is as wide as what holds it, so nothing is said of that. */
export function isLoose(node: Node, { wide, across }: Pick<Place, 'wide' | 'across'>): boolean {
  const { width, least, most, ratio, self } = node
  if (wide === 'exactly' || !begins(self ?? across) || !isFill(width) || least.width !== undefined || most.width !== undefined || ratio !== undefined || isOutlined(node) || isLong(node)) return false
  return node.is === 'words' ? node.align === 'start' : isStack(node) && !isEmpty(node) && !node.scrolls && (node.is === 'column' ? begins(node.across) : node.along === 'start')
}
/** It takes all of a side, and nothing says that it ends before. */
export const fills = (node: Node, name: 'width' | 'height'): boolean => isFill(node[name]) && node.most[name] === undefined && node.ratio === undefined
/** Nobody sees it where something that hugs is wider than it has to be. */
export function isSameWide(node: Node): boolean {
  if (isOutlined(node) || node.width.is !== 'hug') return false
  switch (node.is) {
    case 'words': return node.align === 'start'
    case 'column': return begins(node.across) && !node.kids.some(kid => isFill(kid.width) && !isLoose(kid, { wide: 'at most', across: node.across }))
    case 'row': return node.along === 'start' && !node.kids.some(kid => isFill(kid.width) || kid.pushes.left || kid.pushes.right)
    case 'grid': case 'picture': case 'drawing': case 'field': case 'slot': return false
  }
}
/** Whether something shows how high it is, where it is as high as what holds it. */
const isTall = (node: Node): boolean => isFill(node.height) && isHighSeen(node)
/** What holds something that is as wide as it can get, or that stands at another side, and hugs that. How wide it is has to be found out before. */
export function isHugging(node: Node, wide: Said): boolean {
  if (node.width.is !== 'hug' || wide === 'exactly' || !isStack(node) || node.kids.length < 2 || node.scrolls || node.wraps !== undefined) return false
  const place = { across: node.across, wide: 'at most' } as const
  return node.kids.some(kid => kid.width.is === 'part' || (isFill(kid.width) && (node.is === 'row' || !isLoose(kid, place))) || (node.is === 'column' && (kid.pushes.left || kid.pushes.right || (kid.self !== undefined && !(begins(kid.self) && begins(node.across)) && kid.self !== node.across))))
}
/** Things that reach from the top to the bottom of what holds them, where that is as high as the highest of them. */
export function isReached(node: Node, high: Said): boolean {
  if (high === 'exactly' || node.height.is !== 'hug' || !isStack(node) || node.kids.length < 2) return false
  return node.is === 'row' ? (node.scrolls || !isShared(node)) && node.kids.some(isTall) : node.least.height !== undefined && node.kids.some(({ height, pushes }) => isFill(height) || pushes.top || pushes.bottom)
}

const widthOf = (all: readonly Node[]): number => all.reduce((sum, kid) => sum + (kid.width.is === 'fixed' ? kid.width.px : kid.at?.w ?? 0) + kid.apart.left + kid.apart.right, 0)
/** How wide what it holds can be on the narrowest phone, as far as anybody knows. */
export const leastIn = (node: Node, { room }: Pick<Place, 'room'>, narrow: number): number => (node.width.is === 'hug' ? (room ? room.least - node.apart.left - node.apart.right - node.pad.left - node.pad.right : Infinity) : roomIn(node, narrow).room?.least ?? Infinity)
/** The one that waits until the others of a row have what they ask for, since not all of them have room for that, on this frame or in the `least` that there is. */
export function softIn({ kids, gap, scrolls }: Stack, least: number): Node | undefined {
  if (scrolls || kids.some(kid => isFill(kid.width) || kid.pushes.left || kid.pushes.right)) return undefined
  const widest = kids.filter(canBreak).toSorted((a, b) => (b.at?.w ?? 0) - (a.at?.w ?? 0)).toSorted((a, b) => Number(isBroken(b)) - Number(isBroken(a)))[0]
  return widest && (isBroken(widest) || widthOf(kids) + gap * (kids.length - 1) > least) ? widest : undefined
}
/** What all the others of a row leave free of it on the narrowest phone, for the one that waits for them. */
export const leftFor = (soft: Node, { kids, gap }: Stack, least: number): number => least - widthOf(kids.filter(kid => kid !== soft)) - gap * (kids.length - 1)
/** What waits for nothing has no room there, so all of them have to give way, or go beyond the end. A Row of Flutter asks nobody for that, and takes it for a mistake. */
export function isCrowded(row: Stack, least: number): boolean {
  const { kids, gap, scrolls } = row, soft = softIn(row, least), pushed = kids.filter(({ pushes }) => pushes.left || pushes.right).length
  return !scrolls && widthOf(kids.filter(kid => !isFill(kid.width) && kid !== soft)) + gap * (kids.length - 1 + pushed) > least + 0.5
}
const MOST_SHARES = 20
/** Times this all of these numbers are whole, or nearly so. */
export const wholeBy = (all: readonly number[]): number => Array.from({ length: MOST_SHARES }, (_, i) => i + 1).find(n => all.every(share => Math.abs(share * n - Math.round(share * n)) < 0.01)) ?? MOST_SHARES

const NAMES = ['left', 'top', 'right', 'bottom'] as const
/** `EdgeInsets.all(8)`. */
export function insets(sides: Sides): Dart {
  const { top, right, bottom, left } = sides
  if (left === right && top === bottom) return left === top ? made('EdgeInsets.all', {}, [px(left)]) : made('EdgeInsets.symmetric', { horizontal: left !== 0 && px(left), vertical: top !== 0 && px(top) })
  return made('EdgeInsets.only', Object.fromEntries(NAMES.map(side => [side, sides[side] !== 0 && px(sides[side])])))
}
export const isApart = ({ top, right, bottom, left }: Sides): boolean => Boolean(top || right || bottom || left)

/** How much of something it takes, which in a component can go with what that is given. */
export const partOf = ({ of, by }: Part, nameOf: (taken: string) => string): Dart => (by ? live(`share(${nameOf(by.takes)}, ${number(by.of)})`) : fine(of))
/** A size within the limits that it has. */
export const heldTo = ({ least, most }: Node, name: 'width' | 'height', length: number): number => Math.min(Math.max(length, least[name] ?? 0), most[name] ?? Infinity)

/** `part` is a share of a side, and `out` a size that is larger than there is room for. `wide` and `high` are what is said to what it holds. */
export interface Sized {
  readonly width?: Dart; readonly height?: Dart; readonly limits?: Dart; readonly ratio?: number
  readonly part?: { readonly width?: Part; readonly height?: Part }
  readonly out?: { readonly width?: number; readonly height?: number }
  readonly wide: Said; readonly high: Said
}
const FAR = 'double.infinity'
/** How many px of a side it takes, whatever holds it. */
function lengthOf(node: Node, name: 'width' | 'height', place: Place): number | undefined {
  const size = node[name], came = name === 'width' ? node.at?.w : node.at?.h, said = name === 'width' ? place.wide : place.high
  // In a line it says by what it stands there how wide it would like to be.
  if (size.is === 'fixed') return size.gives && place.in === 'line' && name === 'width' ? undefined : heldTo(node, name, size.px)
  // A field has no size of its own that anybody would want, and nobody knows a part of nothing.
  return (size.is === 'hug' && node.is === 'field' && !isTick(node.kind) && !(name === 'width' && isChoice(node))) || (size.is === 'part' && said === 'nothing' && place.in !== 'line') ? came : undefined
}
/** One of its sides, where it follows from the other. */
function besides(node: Node, across: number | undefined, down: number | undefined, { wide }: Place): readonly [across: number | undefined, down: number | undefined] {
  const { ratio, width, at } = node
  if (ratio === undefined || (across !== undefined && down !== undefined)) return [across, down]
  if (across !== undefined) return [across, across / ratio]
  if (down !== undefined) return [down * ratio, down]
  return at && (width.is === 'hug' || wide === 'nothing') ? [at.w, at.h] : [undefined, undefined]
}
export function sizesOf(node: Node, place: Place): Sized {
  const { width, height, most, ratio, apart } = node, { room } = place, isFree = place.in === 'free', least = leastOf(node), [across, down] = besides(node, lengthOf(node, 'width', place), lengthOf(node, 'height', place), place), isShaped = ratio !== undefined && across === undefined
  const isWide = !isShaped && isFill(width) && place.wide === 'at most' && !isLoose(node, place) && (!isLong(node) || most.width !== undefined || node.look.cuts), isHigh = !isShaped && isFill(height) && place.high === 'at most' && isHighSeen(node)
  const limit = (name: 'width' | 'height', isSaid: boolean) => (isSaid ? {} : { [`min${name === 'width' ? 'Width' : 'Height'}`]: least[name] ? px(least[name]) : undefined, [`max${name === 'width' ? 'Width' : 'Height'}`]: most[name] === undefined ? undefined : px(most[name]) })
  const limits = made('BoxConstraints', { ...limit('width', across !== undefined), ...limit('height', down !== undefined) })
  // What takes a part of a side keeps some free around it, and that is taken from the room before.
  const share = (part: Part, beside: number): Part => { const and = part.by ? part.and ?? 0 : (part.and ?? 0) + part.of * beside; return { ...part, and } }
  const part = { ...(width.is === 'part' && across === undefined && !isFree && place.in !== 'line' ? { width: share(width, apart.left + apart.right) } : {}), ...(height.is === 'part' && down === undefined && !isFree ? { height: share(height, apart.top + apart.bottom) } : {}) }
  // Flutter makes something smaller where there is less room than it asks for, and a browser lets it stick out.
  const out = { ...(room && across !== undefined && place.wide !== 'nothing' && place.in !== 'line' && across > (apart.left < 0 || apart.right < 0 ? room.least : room.w) - apart.left - apart.right + 0.5 ? { width: across } : {}), ...(room?.h !== undefined && down !== undefined && place.high !== 'nothing' && down > room.h - apart.top - apart.bottom + 0.5 ? { height: down } : {}) }
  /** What has an end can say of it no more than that. */
  const within = (said: Said, end: number | undefined): Said => (said === 'nothing' && end !== undefined ? 'at most' : said)
  return {
    ...(across !== undefined && out.width === undefined ? { width: px(across) } : isWide ? { width: FAR } : {}), ...(down !== undefined && out.height === undefined ? { height: px(down) } : isHigh ? { height: FAR } : {}),
    ...(limits.given.length ? { limits } : {}), ...(isShaped ? { ratio } : {}), ...(Object.keys(part).length ? { part } : {}), ...(Object.keys(out).length ? { out } : {}),
    wide: across !== undefined || isWide || part.width || isShaped ? 'exactly' : within(place.wide, most.width), high: down !== undefined || isHigh || part.height || isShaped ? 'exactly' : within(place.high, most.height),
  }
}
