/** The foot of the window: a small quarry for each flow that has no pane, under what it has in common with its neighbours. */

import type { SceneFlow } from '../scene'
import type { Measure } from '../kit/words'
import { FACE } from './fonts'
import type { Rect } from './window'

export interface Quarry extends Rect {
  readonly flow: SceneFlow
  readonly kind: 'over' | 'quiet' | 'off'
}

export interface Foot {
  readonly y: number
  readonly h: number
  /** `y` is the middle of its line. */
  readonly words: readonly { readonly text: string; readonly x: number; readonly y: number }[]
  readonly quarries: readonly Quarry[]
}

export const FOOT_FONT = `600 13px ${FACE.korean}`
/** A quarry is as large as the smallest place a hand finds. */
const QUARRY = 24
const LINE = 27
const X0 = 26

/** `over` are the busy flows that found no room, `idle` those that brought nothing or are switched off. */
export function footOf(over: readonly SceneFlow[], idle: readonly SceneFlow[], width: number, measure: Measure): Omit<Foot, 'y'> | null {
  const quiet = idle.filter((f) => f.on), off = idle.filter((f) => !f.on)
  const parts = ([
    { kind: 'over', text: `외 ${over.length}개`, flows: over },
    { kind: 'quiet', text: '조용함', flows: quiet },
    { kind: 'off', text: '꺼짐', flows: off },
  ] as const).filter(({ flows }) => flows.length > 0)
  if (parts.length === 0) return null
  const right = width - 6, words: { text: string; x: number; y: number }[] = [], quarries: Quarry[] = []
  let x = X0, line = 0
  for (const { kind, text, flows } of parts) {
    const wide = measure(text, FOOT_FONT) + 8
    if (x > X0) {
      const beside = x + 14 + wide + flows.length * QUARRY <= right
      if (beside) x += 14
      else { x = X0; line++ }
    }
    words.push({ text, x, y: 4 + (line + 0.5) * LINE })
    x += wide
    for (const flow of flows) {
      if (x + QUARRY > right) { x = X0 - 2; line++ }
      quarries.push({ flow, kind: kind === 'quiet' && (flow.delivered ?? 0) > 0 ? 'over' : kind, x, y: 4 + line * LINE + (LINE - QUARRY) / 2, w: QUARRY, h: QUARRY })
      x += QUARRY
    }
  }
  return { h: 8 + (line + 1) * LINE, words, quarries }
}
