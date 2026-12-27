/** The frames in which drafts were drawn. */

import type { Draft, Round, Shot } from './design-answers'

export interface Frame { readonly name: string; readonly width: number }

/** At this frame each part of a draft stands in all its states, and nothing of its page is seen. */
export const isOfParts = (name: string) => /^parts( dark)?$/.test(name)

/** Drafts of one design as they lie before a person, from the left. */
export type Lot = Pick<Round, 'design' | 'order' | 'shown'>

/** How a draft is called while the person chooses: by its turn in the lot, never by its number. */
export const nameOf = (index: number) => `${index + 1}번`

/** A page may be this much wider than the window: beside another one it is drawn smaller in any case. */
const WIDER = 1.2

export const shotOf = ({ shown }: Lot, draft: number, frame: string): Shot | undefined =>
  shown[draft]?.find(shot => shot.frame === frame)

/** Every frame that one of the drafts has, the narrowest first and the parts at the end. */
export function framesOf({ order, shown }: Pick<Lot, 'order' | 'shown'>): readonly Frame[] {
  const widths = new Map<string, number>()
  for (const draft of order) {
    for (const { frame, width } of shown[draft] ?? []) widths.set(frame, Math.max(width, widths.get(frame) ?? 0))
  }
  return [...widths].map(([name, width]) => ({ name, width }))
    .sort((one, other) => Number(isOfParts(one.name)) - Number(isOfParts(other.name)) || one.width - other.width)
}

/**
 * The frame that is most like this window: the widest that it has room for, or else the narrowest there is.
 * The parts stand for drafts that have no page.
 */
export function frameLike(frames: readonly Frame[], window: number): Frame | undefined {
  const pages = frames.filter(({ name }) => !isOfParts(name)), some = pages.length > 0 ? pages : frames
  return some.filter(({ width }) => width <= window * WIDER).at(-1) ?? some[0]
}

/** The picture of a draft that stands for it where it is small. */
export function faceOf({ n, shots }: Draft): Shot | undefined {
  const frame = frameLike(framesOf({ order: [n], shown: { [n]: shots } }), window.innerWidth)
  return shots.find(shot => shot.frame === frame?.name)
}

/** `null` when the draft has one. */
export function whyNoPicture({ state, why = '' }: Draft): string | null {
  switch (state) {
    case 'drawn': return null
    case 'drawing': return '그리는 중입니다.'
    case 'not_drawn': return `그리지 못했습니다. ${why}`
    // It may have had one that somebody removed.
    case 'never_drawn': return `지금은 그림이 없습니다. ${why}`
  }
}

/** The pictures of these frames, all drafts of one frame before those of the next. */
export const picturesIn = (lot: Lot, frames: readonly (Frame | undefined)[]): readonly string[] =>
  frames.flatMap(frame => lot.order.flatMap(draft => (frame && shotOf(lot, draft, frame.name)?.picture) ?? []))
