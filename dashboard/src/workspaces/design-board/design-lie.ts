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

/** How large a page of this width is drawn: at real size, and smaller only when its pane is. */
export const scaleFor = (pane: number, page: number) => (pane < page * NEARLY ? pane / page : 1)
