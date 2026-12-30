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
  return Math.max(1, Math.min(count, Math.max(width < ROOM_FOR_TWO ? 1 : 2, Math.floor(width / page))))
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

/** How large the pages are drawn: as their panes allow, or at so many screen pixels to one of the page. */
export type ZoomMode = 'fit' | number

/** The sizes that have a button. */
const BUTTONS = [0.5, 1, 2]
export const ZOOM_LEVELS: readonly ZoomMode[] = ['fit', ...BUTTONS]
/** A pinch stops anywhere up to here. */
const NEAREST = 8
/** The sizes that a key goes to. It goes as near as a pinch, and there is no room for so many buttons. */
const STEPS = [...BUTTONS, 4, NEAREST]
const ZOOM_EPSILON = 0.01

/** How large a page of this width is drawn: at real size, and smaller only when its pane is, unless zoomed explicitly. */
export function scaleFor(pane: number, page: number, zoom: ZoomMode = 'fit'): number {
  if (zoom !== 'fit') return zoom
  return pane < page * NEARLY ? pane / page : 1
}

/** When a revision opens, keep the entire drawing in view if it fits.
 * A tall drawing stays at the place the reader is describing. */
export function revisionScrollTop(current: number, start: number, drawing: number, available: number): number {
  if (drawing <= 0 || drawing > available) return current
  const first = Math.max(0, Math.ceil(start + drawing - available))
  return Math.min(start, Math.max(first, current))
}

/** The next larger step. `fitScale` is how large the pages are when they fit. */
export function zoomIn(current: ZoomMode, fitScale: number): ZoomMode {
  const scale = current === 'fit' ? fitScale : current
  return STEPS.find(step => step > scale + ZOOM_EPSILON) ?? current
}

/** The next smaller step. */
export function zoomOut(current: ZoomMode, fitScale: number): ZoomMode {
  const scale = current === 'fit' ? fitScale : current
  const smaller = STEPS.filter(step => step < scale - ZOOM_EPSILON)
  return smaller.at(-1) ?? (fitScale < scale ? 'fit' : current)
}

/** So many times as large, for a pinch. Smaller than what fits is only what a button made so, and a pinch leads out of there. */
export function zoomBy(current: ZoomMode, by: number, fitScale: number): ZoomMode {
  const scale = current === 'fit' ? fitScale : current
  const next = Math.min(NEAREST, scale * by)
  if (scale < fitScale) return Math.max(scale, next)
  return next > fitScale ? next : 'fit'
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
