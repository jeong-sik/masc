/** The frames in which the drafts of a question were drawn. */

import type { Draft, Round, Shot } from './design-answers'

export interface Frame { readonly name: string; readonly width: number }

/** How a draft is called while the person chooses: by its turn in the lot, never by its number. */
export const nameOf = (index: number) => `${index + 1}번`

/** A page may be this much wider than the window: beside another one it is drawn smaller in any case. */
const WIDER = 1.2

export const shotOf = (round: Round, draft: number, frame: string): Shot | undefined =>
  round.shown[draft]?.find(shot => shot.frame === frame)

/** Every frame that one of the drafts has, the narrowest first. */
export function framesOf(round: Round): readonly Frame[] {
  const widths = new Map<string, number>()
  for (const draft of round.order) {
    for (const { frame, width } of round.shown[draft] ?? []) widths.set(frame, Math.max(width, widths.get(frame) ?? 0))
  }
  return [...widths].map(([name, width]) => ({ name, width })).sort((one, other) => one.width - other.width)
}

/** The frame that is most like this window: the widest that it has room for, or else the narrowest there is. */
export const frameLike = <T extends { readonly width: number }>(frames: readonly T[], window: number): T | undefined =>
  frames.filter(({ width }) => width <= window * WIDER).at(-1) ?? frames[0]

/** The page of a draft that stands for it where it is small. */
export const faceOf = ({ shots }: Draft): Shot | undefined =>
  frameLike([...shots].sort((one, other) => one.width - other.width), window.innerWidth)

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
export const picturesIn = (round: Round, frames: readonly (Frame | undefined)[]): readonly string[] =>
  frames.flatMap(frame => round.order.flatMap(draft => (frame && shotOf(round, draft, frame.name)?.picture) ?? []))
