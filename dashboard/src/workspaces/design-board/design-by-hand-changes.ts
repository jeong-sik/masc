/** What a person changes in a draft by hand, before any of it is kept. Every change names its element by the mark that it has in
 *  the draft as it is, so each stays true whatever else is changed. */

import type { MeasuredElement } from './design-answers'
import type { Point } from './design-elements'

/** So many px, as much as what it holds needs, or all the room that it has where it stands. */
export type Extent = number | 'hug' | 'fill'
/** In px: at the top, the right, the bottom and the left. */
export type Pads = readonly [number, number, number, number]

/** What an element is given, as the engine takes it (`Given` in tools/design/src/protocol.ts). A colour or a size of letters is a
 *  name of the foundation, or `#1a2b3c` and so many px. */
export interface Given {
  /** From where it lies in the draft. What is around it stays. */
  readonly moved?: Point
  readonly width?: Extent
  readonly height?: Extent
  readonly pads?: Pads
  readonly gap?: number
  readonly radius?: number
  /** From 0 to 1. */
  readonly opacity?: number
  readonly ground?: string
  readonly ink?: string
  readonly size?: string | number
  readonly weight?: number
  /** The height of its lines, by the size of its letters. */
  readonly lead?: number
  /** Between its letters, in em. */
  readonly tracking?: number
  readonly align?: 'start' | 'center' | 'end'
}

/** The screens from so many px on, and those below so many. */
export interface Widths { readonly from?: number; readonly below?: number }

/** Where a gift counts: at one place of a part or at every one, and on all screens or `only` on some. */
export interface Reach { readonly every: boolean; readonly only?: Widths }

export interface Gift extends Reach {
  readonly kind: 'give'
  readonly mark: string
  /** The page that the person had before them. */
  readonly frame: string
  readonly given: Given
}

/** Beside which of its neighbours an element goes. */
export interface Slot { readonly where: 'before' | 'after'; readonly of: string }

export interface Move extends Slot {
  readonly kind: 'move'
  readonly mark: string
  /** How far the person has drawn it. It is seen there until a picture shows it in its new place. */
  readonly by?: Point
}

export type Change = Gift | Move
export type Changes = readonly Change[]

/** The studio takes no larger length (`MOST_PX` in tools/design/src/serve/questions.ts). */
export const MOST_PX = 100_000

/** There is one empty list, by which a draft without changes is known. */
export const NOTHING: Changes = []
export const STILL: Point = { x: 0, y: 0 }

const isGift = (change: Change): change is Gift => change.kind === 'give'
const isMove = (change: Change): change is Move => change.kind === 'move'
const round = (n: number) => Number(n.toFixed(3))
export const sum = (one: Point, other: Point): Point => ({ x: round(one.x + other.x), y: round(one.y + other.y) })
const less = (one: Point, other: Point): Point => ({ x: round(one.x - other.x), y: round(one.y - other.y) })

/** The same without what only this browser needs. */
export const forStudio = (changes: Changes): readonly (Gift | Omit<Move, 'by'>)[] =>
  changes.map(change => isGift(change) ? change : { kind: change.kind, mark: change.mark, where: change.where, of: change.of })

const holdsOn = ({ only }: Reach, width: number) =>
  (only?.from === undefined || width >= only.from) && (only?.below === undefined || width < only.below)

/** Of two gifts the one with the higher rank is seen: what counts at one place of a part, and then what counts on some screens. */
const rankOf = ({ every, only }: Reach) => (every ? 0 : 2) + (only === undefined ? 0 : 1)
const isSame = (one: Reach, other: Reach) =>
  one.every === other.every && one.only?.from === other.only?.from && one.only?.below === other.only?.below

/** The screens that a page of this width stands for: from there to the next wider page. The narrowest one stands for all that are
 *  smaller, and one without others for every screen. */
export function screensOf(width: number, pages: readonly number[]): Widths | undefined {
  const wider = pages.filter(one => one > width)
  const from = pages.some(one => one < width) ? { from: width } : {}
  const below = wider.length > 0 ? { below: Math.min(...wider) } : {}
  return 'from' in from || 'below' in below ? { ...from, ...below } : undefined
}

function without(changes: Changes, mark: string, names: readonly string[], counts: (gift: Gift) => boolean): Changes {
  return changes.flatMap((change): Changes => {
    if (!isGift(change) || change.mark !== mark || !counts(change) || !names.some(name => Object.hasOwn(change.given, name))) return [change]
    const given: Given = Object.fromEntries(Object.entries(change.given).filter(([name]) => !names.includes(name)))
    return Object.keys(given).length === 0 ? [] : [{ ...change, given }]
  })
}

/** One gift more. What was given before does not hide it from whoever looks at a page of this width. */
export function give(changes: Changes, gift: Gift, width: number): Changes {
  const { mark } = gift
  const seen = without(changes, mark, Object.keys(gift.given), other => rankOf(other) > rankOf(gift) && holdsOn(other, width))
  const place = seen.findIndex(change => isGift(change) && change.mark === mark && isSame(change, gift))
  const had = seen[place]
  const { moved, ...rest }: Given = { ...(had !== undefined && isGift(had) ? had.given : {}), ...gift.given }
  // Back where it was, it is not moved any more, unless that says so against another gift.
  const others = seen.some((change, at) => at !== place && isGift(change) && change.mark === mark && change.given.moved !== undefined)
  const given: Given = moved === undefined || (moved.x === 0 && moved.y === 0 && !others) ? rest : { moved, ...rest }
  const next = Object.keys(given).length === 0 ? [] : [{ ...gift, given }]
  return place < 0 ? [...seen, ...next] : [...seen.slice(0, place), ...next, ...seen.slice(place + 1)]
}

/** Lets what an element was given at one reach count at another one. */
export function reachOn(changes: Changes, mark: string, from: Reach, to: Reach, width: number): Changes {
  const had = changes.find((change): change is Gift => isGift(change) && change.mark === mark && isSame(change, from))
  if (had === undefined || isSame(from, to)) return changes
  return give(changes.filter(change => change !== had), { ...had, every: to.every, only: to.only }, width)
}

/** All that an element is given on a page of this width. */
export const givenTo = (changes: Changes, mark: string, width: number): Given =>
  changes.filter((change): change is Gift => isGift(change) && change.mark === mark && holdsOn(change, width))
    .sort((one, other) => rankOf(one) - rankOf(other))
    .reduce<Given>((all, { given }) => ({ ...all, ...given }), {})

/** The moves that a picture does not show, when it was drawn with these changes. */
const movesSince = (changes: Changes, drawn: Changes) => changes.filter(isMove).filter(move => !drawn.includes(move))

/** How far the person has an element from where a picture shows it. */
export function asideOf(mark: string, changes: Changes, drawn: Changes, width: number): Point {
  if (changes === drawn) return STILL
  const { moved: now = STILL } = givenTo(changes, mark, width)
  const carried = movesSince(changes, drawn).filter(move => move.mark === mark).at(-1)?.by
  if (carried !== undefined) return sum(carried, now)
  const { moved: then = STILL } = givenTo(drawn, mark, width)
  return less(now, then)
}

/** An element where the person has it. A picture shows that only once the studio has drawn it. */
export interface Placed {
  /** As the picture shows it. */
  readonly item: MeasuredElement
  /** As the person has it, and what holds it, too. */
  readonly box: MeasuredElement
  readonly outer: MeasuredElement | undefined
  /** How far it went from its place in the picture: along with what holds it, and by itself. */
  readonly along: Point
  readonly by: Point
}

/** So far is an element from its place in the picture. */
export const farOf = ({ along, by }: Placed): Point => sum(along, by)

/** All elements of a page, in their order there: whatever holds others stands before them. */
export function placedOn(elements: readonly MeasuredElement[], changes: Changes, drawn: Changes, width: number): readonly Placed[] {
  const all: Placed[] = []
  for (const item of elements) {
    const outer = item.around === undefined ? undefined : all[item.around]
    const along = outer === undefined ? STILL : farOf(outer), by = asideOf(item.mark, changes, drawn, width)
    all.push({ item, box: boxNow(item, sum(along, by), changes, drawn, width), outer: outer?.box, along, by })
  }
  return all
}

function boxNow(item: MeasuredElement, far: Point, changes: Changes, drawn: Changes, screen: number): MeasuredElement {
  if (changes === drawn) return item
  const now = givenTo(changes, item.mark, screen), then = givenTo(drawn, item.mark, screen)
  const side = (name: 'width' | 'height') => {
    const asked = now[name]
    return typeof asked === 'number' && asked !== then[name] ? asked : item[name]
  }
  const width = side('width'), height = side('height')
  return far.x === 0 && far.y === 0 && width === item.width && height === item.height ? item : { ...item, ...sum(item, far), width, height }
}

/** An element is let go so far from where the picture shows it: in a slot between its neighbours, or anywhere. */
export function laid(
  changes: Changes, drawn: Changes, { mark, frame, every, only }: Omit<Gift, 'kind' | 'given'>, by: Point, slot: Slot | null, width: number,
): Changes {
  // The picture does not show where it went since then, and from there it was taken away again.
  const since = movesSince(changes, drawn)
  const rest = changes.filter(change => !(isMove(change) && change.mark === mark && since.includes(change)))
  if (slot === null) {
    const { moved = STILL } = givenTo(drawn, mark, width)
    return give(rest, { kind: 'give', mark, frame, every, only, given: { moved: sum(moved, by) } }, width)
  }
  return ordered(without(rest, mark, ['moved'], () => true), { kind: 'move', mark, ...slot, by })
}

/** Of two moves of an element without another one between them, only the last says where it goes. */
export function ordered(changes: Changes, move: Move): Changes {
  const last = changes.filter(isMove).at(-1)
  return [...(last?.mark === move.mark ? changes.filter(change => change !== last) : changes), move]
}

const holds = (box: MeasuredElement, { x, y }: Point) =>
  x >= box.x && x <= box.x + box.width && y >= box.y && y <= box.y + box.height
type Axis = 'x' | 'y'
const SIZE = { x: 'width', y: 'height' } as const
const endOf = (box: MeasuredElement, axis: Axis) => box[axis] + box[SIZE[axis]]
const middleOf = (box: MeasuredElement, axis: Axis) => box[axis] + box[SIZE[axis]] / 2

/** What stands in a row, a column or a grid with an element, itself among them, in the order of the page. */
export function rowOf(elements: readonly MeasuredElement[], item: MeasuredElement): readonly MeasuredElement[] {
  const stands = ({ room }: MeasuredElement) => room?.among !== undefined && room.free !== true
  if (item.around === undefined || !stands(item)) return []
  return elements.filter(one => one.around === item.around && stands(one))
}

/** The way in which these follow each other, each after the end of the one before. A row that is broken into several has none. */
function axisOf(row: readonly MeasuredElement[], item: MeasuredElement): Axis | null {
  const follows = (axis: Axis) => row.every((one, at) => at === 0 || one[axis] >= endOf(row[at - 1]!, axis) - 1)
  const [first, second]: readonly [Axis, Axis] = item.room?.among === 'row' ? ['x', 'y'] : ['y', 'x']
  return follows(first) ? first : follows(second) ? second : null
}

/** Between which neighbours an element comes when it is let go so far from its place. None where it stays between the same ones, or
 *  outside of what holds them. */
export function slotAt(elements: readonly MeasuredElement[], item: MeasuredElement, by: Point): Slot | null {
  const row = rowOf(elements, item), outer = item.around === undefined ? undefined : elements[item.around]
  const at = { x: middleOf(item, 'x') + by.x, y: middleOf(item, 'y') + by.y }
  if (row.length < 2 || outer === undefined || !holds(outer, at)) return null
  const from = row.indexOf(item), axis = axisOf(row, item)
  // In a line it takes its turn after all whose middle it has passed, and in a grid the place of the one that it lies on.
  const to = axis === null ? row.findIndex(one => one !== item && holds(one, at))
    : row.filter(one => one !== item && middleOf(one, axis) < at[axis]).length
  const taken = row[to]
  return taken === undefined || to === from ? null : { where: to > from ? 'after' : 'before', of: taken.mark }
}

/** Where a slot is on the page: a line between two neighbours, or in a grid the box whose place is taken. */
export function landingOf(elements: readonly MeasuredElement[], item: MeasuredElement, { where, of }: Slot) {
  const row = rowOf(elements, item), at = row.findIndex(({ mark }) => mark === of), taken = row[at]
  if (taken === undefined) return null
  const { x, y, width, height } = taken, axis = axisOf(row, item)
  if (axis === null) return { x, y, width, height, axis }
  const isBefore = where === 'before'
  const edge = isBefore ? taken[axis] : endOf(taken, axis)
  const beside = row[at + (isBefore ? -1 : 1)]
  const gap = item.around === undefined ? 0 : elements[item.around]?.room?.sets?.gap ?? 0
  // Without a neighbour on that side there is as much room as between the others.
  const other = beside === undefined || beside === item ? edge + (isBefore ? -gap : gap) : isBefore ? endOf(beside, axis) : beside[axis]
  const line = round((edge + other) / 2)
  return axis === 'x' ? { x: line, y, width: 0, height, axis } : { x, y: line, width, height: 0, axis }
}

/** The next slot towards the start or the end of its row, as that stands with all that was moved. */
export function slotBeside(
  elements: readonly MeasuredElement[], item: MeasuredElement, changes: Changes, drawn: Changes, way: -1 | 1,
): Slot | null {
  const order = movesSince(changes, drawn).reduce<readonly string[]>((marks, { mark, where, of }) => {
    if (!marks.includes(mark) || !marks.includes(of)) return marks
    const others = marks.filter(one => one !== mark), at = others.indexOf(of) + (where === 'before' ? 0 : 1)
    return [...others.slice(0, at), mark, ...others.slice(at)]
  }, rowOf(elements, item).map(({ mark }) => mark))
  const at = order.indexOf(item.mark), of = at < 0 ? undefined : order[at + way]
  return of === undefined ? null : { where: way < 0 ? 'before' : 'after', of }
}

const EXTENTS = { hug: '내용만큼', fill: '꽉 채움' } as const
const ALIGNS = { start: '왼쪽', center: '가운데', end: '오른쪽' } as const
const extent = (to: Extent) => typeof to === 'number' ? `${to}px` : EXTENTS[to]

function sayGiven({ moved, width, height, pads, gap, radius, opacity, ground, ink, size, weight, lead, tracking, align }: Given): readonly string[] {
  const way = (by: number, more: string, less: string) => by === 0 ? [] : [`${by > 0 ? more : less} ${Math.abs(by)}px`]
  const one = <T>(value: T | undefined, say: (value: T) => string) => value === undefined ? [] : [say(value)]
  return [
    ...(moved === undefined ? [] : [...way(moved.x, '오른쪽', '왼쪽'), ...way(moved.y, '아래', '위')]),
    ...one(width, to => `폭 ${extent(to)}`), ...one(height, to => `높이 ${extent(to)}`),
    ...one(pads, to => `안쪽 여백 ${to.join(' ')}px`), ...one(gap, to => `간격 ${to}px`),
    ...one(radius, to => `모서리 ${to}px`), ...one(opacity, to => `불투명도 ${round(to * 100)}%`),
    ...one(ground, to => `배경 ${to}`), ...one(ink, to => `글자색 ${to}`),
    ...one(size, to => `글자 크기 ${typeof to === 'number' ? `${to}px` : to}`), ...one(weight, to => `굵기 ${to}`),
    ...one(lead, to => `줄 높이 ${to}`), ...one(tracking, to => `자간 ${to}em`), ...one(align, to => `${ALIGNS[to]} 맞춤`),
  ]
}

/** How wide these screens are. */
export function sayScreens({ from, below }: Widths): string {
  if (below === undefined) return from === undefined ? '모든 화면' : `${from}px부터`
  return from === undefined ? `${below}px 미만` : `${from}–${below - 1}px`
}

function sayReach({ every, only }: Reach): string {
  const says = [...(every ? ['모든 자리'] : []), ...(only === undefined ? [] : [sayScreens(only)])]
  return says.length === 0 ? '' : ` (${says.join(', ')})`
}

/** How many things were changed. */
export const countOf = (changes: Changes): number =>
  changes.reduce((sum, change) => sum + (isGift(change) ? Object.keys(change.given).length : 1), 0)

/** All that was changed, for whoever reads the history of the design. */
export function sayChanges(changes: Changes, nameOf: (mark: string) => string): string {
  const said = new Map<string, readonly string[]>()
  for (const change of changes) {
    const say = isGift(change) ? sayGiven(change.given).map(one => `${one}${sayReach(change)}`)
      : [`「${nameOf(change.of)}」 ${change.where === 'before' ? '앞' : '뒤'}으로`]
    said.set(change.mark, [...said.get(change.mark) ?? [], ...say])
  }
  return [...said].map(([mark, says]) => `「${nameOf(mark)}」 ${says.join(', ')}`).join(' · ')
}
