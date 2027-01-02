/** The frames in which drafts were drawn. */

import type { Drawing, Round, Shot } from './design-answers'

export interface Frame { readonly name: string; readonly width: number }

/** Drafts of one design as they lie before a person, from the left. */
export interface Lot extends Pick<Round, 'design' | 'order' | 'shown'> {
  /** Somebody is still to choose, and reads first what they see themselves. What Keepers said there stays away. */
  readonly unanswered?: boolean
  /** The person can change these drafts by hand here. */
  readonly isChangeable?: boolean
}

/** How a draft is called while the person chooses: by its turn in the lot, never by its number. */
export const nameOf = (index: number) => `${index + 1}번`

/** A page may be this much wider than the window: beside another one it is drawn smaller in any case. */
const WIDER = 1.2

export const shotOf = ({ shown }: Lot, draft: number, frame: string): Shot | undefined =>
  shown[draft]?.find(shot => shot.frame === frame)

/** Every frame that one of the drafts has, the narrowest first. */
export function framesOf({ order, shown }: Lot): readonly Frame[] {
  const widths = new Map<string, number>()
  for (const draft of order) {
    for (const { frame, width } of shown[draft] ?? []) widths.set(frame, Math.max(width, widths.get(frame) ?? 0))
  }
  return [...widths].map(([name, width]) => ({ name, width })).sort((one, other) => one.width - other.width)
}

/** The frame that is most like this window: the widest that it has room for, or else the narrowest there is. */
export const frameLike = <T extends { readonly width: number }>(frames: readonly T[], window: number): T | undefined =>
  frames.filter(({ width }) => width <= window * WIDER).at(-1) ?? frames[0]

/** The page of a draft that stands for it where it is small. */
export const faceOf = ({ shots }: Pick<Drawing, 'shots'>, width = window.innerWidth): Shot | undefined =>
  frameLike([...shots].sort((one, other) => one.width - other.width), width)

/** Its letters are the largest where it is very small. */
export const narrowestOf = ({ shots }: Pick<Drawing, 'shots'>): Shot | undefined =>
  [...shots].sort((one, other) => one.width - other.width)[0]

/** `null` when the draft has one. */
export function whyNoPicture({ state, why = '' }: Drawing): string | null {
  switch (state) {
    case 'drawn': return null
    case 'drawing': return '그리는 중입니다.'
    case 'not_drawn': return `그리지 못했습니다. ${why}`
  }
}
