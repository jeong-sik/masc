/** Where the drafts lie. A place is counted from the left and a draft by its turn in the lot's order, both from 0. */

import type { Screen } from './design-still'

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
/** Under the end of a page there is room for the clip, so that nothing of the page stays behind it. */
export const UNDER_THE_END = 88
/** A low stage does not make a window smaller than this: what is in it has to be read, and hit. */
const SMALLEST_WINDOW = 0.7
/** Nor lower than this, in rows of the page. A page of a telephone would take it for one that lies on its side. */
const LOWEST_WINDOW = 400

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

/** How large a page of this width is drawn: at real size, and smaller only when its pane or `most` is, unless zoomed explicitly. */
export function scaleFor(pane: number, page: number, zoom: ZoomMode = 'fit', most = Infinity): number {
  if (zoom !== 'fit') return zoom
  return Math.min(most, pane < page * NEARLY ? pane / page : 1)
}

interface Size { readonly width: number; readonly height: number }

/**
 * How large a window like this screen is drawn at most, for all of it to be in view. On a telephone a page is as large as it
 * is, and its window has fewer rows. There it gets smaller only when it would have too few.
 */
export function wholeFor(stage: Size, { height, fixed }: Screen): number {
  if (fixed) return Infinity
  const rows = stage.width < ROOM_FOR_TWO ? LOWEST_WINDOW : height
  return Math.max(SMALLEST_WINDOW, (stage.height - UNDER_THE_END) / rows)
}

/**
 * This screen as a window on the stage. Where all its rows are not in view it is lower: a finger in the window moves the
 * page and not the stage, and nobody would get to what lies at its lower edge.
 */
export function windowOn(stage: Size, screen: Screen, scale: number): Screen {
  // A poster or a card has no other rows, and does not move.
  if (screen.fixed) return screen
  const inView = Math.round((stage.height - UNDER_THE_END) / scale)
  return { ...screen, height: Math.min(screen.height, Math.max(LOWEST_WINDOW, inView)) }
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
