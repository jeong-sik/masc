/** Where the drafts lie. A place is counted from the left and a draft by its turn in the lot's order, both from 0. */

/** The draft in each place. */
export type Lying = readonly number[]

/** What a held key or finger shows until it is let go. */
export type Held =
  /** The drafts at both sides of a seam, each where the other was. `place` is the one at its left. */
  | { readonly kind: 'seam'; readonly place: number }
  /** A draft in the place of another one that stands. */
  | { readonly kind: 'draft'; readonly draft: number; readonly place: number }

/** From this width on two drafts have room beside each other. */
const ROOM_FOR_TWO = 720
export const isWide = (width: number) => width >= ROOM_FOR_TWO
/** A page that is nearly as wide as its pane is drawn up to its edges. */
const NEARLY = 1.15

export const asDrawn = (count: number): Lying => Array.from({ length: count }, (_, draft) => draft)

export function swapped(lying: Lying, one: number, other: number): Lying {
  return lying.map((draft, place) => (place === one ? lying[other]! : place === other ? lying[one]! : draft))
}

export function lyingWhile(lying: Lying, held: Held | null): Lying {
  switch (held?.kind) {
    case undefined: return lying
    case 'seam': return swapped(lying, held.place, held.place + 1)
    case 'draft': return swapped(lying, lying.indexOf(held.draft), held.place)
  }
}

/** As many drafts as fit at real size, but two where there is room for two: one alone has nothing beside it. */
export function seatsFor(width: number, page: number, count: number): number {
  return Math.max(1, Math.min(count, Math.max(isWide(width) ? 2 : 1, Math.floor(width / page))))
}

/** The width of one place. Drafts beside each other touch; a draft alone has the whole width. */
export const paneFor = (width: number, page: number, seats: number) => (seats === 1 ? width : Math.min(width / seats, page))

/** So wide is the panel about an element, where it stands beside the drafts. */
export const PANEL = 320

/** Where the middle of the drafts is that stand on a stage, and whether that panel has room at their right. They lie there from the start
 *  as if it was open, so that it moves nothing when it comes. */
export function groundFor(stage: number, across: number, hasPanel: boolean): { readonly middle: number; readonly hasSide: boolean } {
  const hasSide = hasPanel && stage - across >= PANEL
  return { hasSide, middle: hasSide ? Math.min(stage / 2, stage - PANEL - across / 2) : Math.max(stage, across) / 2 }
}

/** The places of the drafts, across. */
export interface Row {
  /** Where each of them begins. */
  readonly lefts: readonly number[]
  /** How wide each of them is. */
  readonly slot: number
  readonly width: number
}

/** The drafts that stand lie around the middle, and touch. The others follow at the right, from the edge of the stage on. */
export function rowOf({ stage, middle, slot, seats, count }: {
  readonly stage: number; readonly middle: number; readonly slot: number; readonly seats: number; readonly count: number
}): Row {
  const first = middle - (seats * slot) / 2
  const edge = Math.max(stage, seats * slot)
  const lefts = Array.from({ length: count }, (_, place) => (place < seats ? first + place * slot : edge + (place - seats) * slot))
  return { lefts, slot, width: edge + (count - seats) * slot }
}

/** The place that lies at so many pixels from the beginning of the row, or the last one before. */
export const placeAt = ({ lefts }: Row, across: number) => Math.max(0, lefts.filter(left => left <= across).length - 1)

/** Where that same spot of a draft lies when the row is laid out anew. */
export function spotIn(was: Row, now: Row, across: number): number {
  const place = Math.min(placeAt(was, across), now.lefts.length - 1)
  return now.lefts[place]! + (across - was.lefts[place]!) * (now.slot / was.slot)
}

/** The places that are in front of the person when that spot of the row is in the middle of a stage of this width: half of
 *  what could be in sight of them is. */
export const placesIn = ({ lefts, slot }: Row, across: number, stage: number): readonly number[] => lefts.flatMap((left, place) => {
  const inSight = Math.min(left + slot, across + stage / 2) - Math.max(left, across - stage / 2)
  return inSight >= Math.min(slot, stage) / 2 - 1 ? [place] : []
})

/** How large the pages are drawn: as their panes allow, or at so many screen pixels to one of the page. */
export type Size = 'fit' | number
/** What the person asks for. `whole` is as large as all of the drafts can be, each from its top to its end, in one view. */
export type ZoomMode = Size | 'whole'

/** The sizes that have a button. */
const BUTTONS = [0.5, 1, 2]
export const ZOOM_LEVELS: readonly ZoomMode[] = ['whole', 'fit', ...BUTTONS]
/** A pinch stops anywhere up to here. */
const NEAREST = 8
/** The sizes that a key goes to. It goes as near as a pinch, and there is no room for so many buttons. */
const STEPS = [...BUTTONS, 4, NEAREST]
const ZOOM_EPSILON = 0.01

/** However small the drafts are drawn, their clips lie apart, and with so many drafts that they would not all be in view, close
 *  to each other. */
const APART = 168
const CLOSE = 128
/** Under the end of a page there is room for the clip, so that nothing of the page stays behind it. */
export const UNDER_THE_END = 88
/** So much of the width the drafts take when all of them are in view. The rest is the mat around them. */
const WHOLE = 0.92

/** How wide the places of the drafts are when all of them lie in one row. */
export const slotFor = (drawn: number, stage: number, count: number) =>
  Math.max(drawn, CLOSE, Math.min(APART, (stage * WHOLE) / count))

/** How large a page of this width is drawn: at real size, and smaller only when its pane is, unless zoomed explicitly. */
export function scaleFor(pane: number, page: number, size: Size = 'fit'): number {
  if (size !== 'fit') return size
  return pane < page * NEARLY ? pane / page : 1
}

/** How large the pages are when all of them are in view. `head` is as high as what stands above them. A long one goes out of
 *  sight, so that the drafts have half of the stage at least. */
export function wholeFor({ width, height, head, page, tall, count, fitScale }: {
  readonly width: number; readonly height: number; readonly head: number
  readonly page: number; readonly tall: number; readonly count: number; readonly fitScale: number
}): number {
  const down = Math.max(height / 2, height - head - UNDER_THE_END)
  return Math.min(fitScale, (width * WHOLE) / (page * count), down / tall)
}

/** When a revision opens, keep the entire drawing in view if it fits.
 * A tall drawing stays at the place the reader is describing. */
export function revisionScrollTop(current: number, start: number, drawing: number, available: number): number {
  if (drawing <= 0 || drawing > available) return current
  const first = Math.max(0, Math.ceil(start + drawing - available))
  return Math.min(start, Math.max(first, current))
}

/** How large the pages are in the two sizes that depend on the stage. */
export interface Scales { readonly fit: number; readonly whole: number }

const drawnAt = (mode: ZoomMode, scales: Scales) => (typeof mode === 'number' ? mode : scales[mode])

/** The next larger step. */
export function zoomIn(current: ZoomMode, scales: Scales): ZoomMode {
  const scale = drawnAt(current, scales)
  return STEPS.find(step => step > scale + ZOOM_EPSILON) ?? current
}

/** The next smaller step. The last one has all of the drafts in view. */
export function zoomOut(current: ZoomMode, scales: Scales): ZoomMode {
  const scale = drawnAt(current, scales)
  const smaller = STEPS.filter(step => step < scale - ZOOM_EPSILON).at(-1)
  if (scales.whole < scale - ZOOM_EPSILON && (smaller === undefined || scales.whole > smaller)) return 'whole'
  return smaller ?? (scales.fit < scale ? 'fit' : current)
}

/** So many times as large, for a pinch. It ends where the drafts are half as large as when all of them are in view. */
export function zoomBy(current: ZoomMode, by: number, scales: Scales): number {
  return Math.max(scales.whole / 2, Math.min(NEAREST, drawnAt(current, scales) * by))
}

/** The part of a page that one window shows, in rows of the page, and how far the page is scrolled in it. */
export interface Part { readonly from: number; readonly to: number; readonly scroll: number }

/** A page in windows of this height, one below the other. The last one is scrolled to the end, and shows what the one above it does not. */
export function partsOf(page: number, window: number): readonly Part[] {
  return Array.from({ length: Math.ceil(page / window) }, (_, index) => {
    const from = index * window
    return { from, to: Math.min(page, from + window), scroll: Math.max(0, Math.min(from, page - window)) }
  })
}

/** Which part each window shows. One that is still wanted stays, and the windows that nobody needs any more take what is new. */
export function shared(had: readonly number[], wanted: readonly number[]): readonly number[] {
  const come = wanted.filter(part => !had.includes(part))
  if (come.length === 0) return had
  return [...had.map(part => (wanted.includes(part) ? part : come.shift() ?? part)), ...come]
}
