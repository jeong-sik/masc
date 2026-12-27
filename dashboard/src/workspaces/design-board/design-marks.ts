/** What a person has marked on a question and not handed in. It is kept in this browser and nowhere else, for that person
 *  alone (`Board.marksScope`). */

import type { Signal } from '@preact/signals-react'
import { persistentSignal } from '../../lib/persisted-ui-signal'
import { Schema, type WireSchema } from '../../lib/wire-schema'
import { ASPECTS, type Aspect, type Round } from './design-answers'

/** This draft, or: they are alike, none of them. */
export type Which = { readonly kind: 'this'; readonly draft: number } | { readonly kind: 'alike' | 'none' }

export interface Marks {
  readonly which: Which | null
  readonly because: readonly Aspect[]
  readonly words: string
}

const NO_MARKS: Marks = { which: null, because: [], words: '' }

/** What the person says with a mark. It is said of several drafts, or of the only one. */
export function sayingOf(kind: Which['kind'], { order }: Round): string {
  const single = order.length === 1
  switch (kind) {
    case 'this': return single ? '이대로 좋습니다' : '이것'
    case 'alike': return '비슷합니다'
    case 'none': return single ? '다시 그려 주세요' : '다 별로입니다'
  }
}

/** Words alone are an answer too. */
export const saysSomething = ({ which, words }: Marks) => which !== null || words.trim() !== ''

const MarksShape: WireSchema<Marks> = Schema.Struct({
  which: Schema.NullOr(Schema.Union(
    Schema.Struct({ kind: Schema.Literal('this'), draft: Schema.Int }),
    Schema.Struct({ kind: Schema.Literal('alike', 'none') }),
  )),
  because: Schema.Array(Schema.Literal(...ASPECTS)),
  words: Schema.String,
})
const readMarks = Schema.decodeUnknownSync(MarksShape)

const kept = new Map<string, Signal<Marks>>()

/** Each question has a key of its own, so that two open tabs do not write over each other's questions. */
const keyOf = (scope: string, round: Round) => `dashboard:design-board:${JSON.stringify([scope, round.ask])}`

function keptMarks(key: string): Signal<Marks> {
  const had = kept.get(key)
  if (had !== undefined) return had
  const marks = persistentSignal<Marks>({ key, defaultValue: NO_MARKS, deserialize: raw => readMarks(JSON.parse(raw)) })
  kept.set(key, marks)
  return marks
}

/** A mark on a draft or a reason that this question does not have is no mark. */
export function marksOn(scope: string, round: Round): Marks {
  const { which, because, words } = keptMarks(keyOf(scope, round)).value
  return {
    which: which?.kind === 'this' && !round.order.includes(which.draft) ? null : which,
    because: because.filter(aspect => round.differ.includes(aspect)),
    words,
  }
}

export function mark(scope: string, round: Round, change: Partial<Marks>): void {
  const marks = keptMarks(keyOf(scope, round))
  marks.value = { ...marks.peek(), ...change }
}

/** The question has its answer: nothing marked here can become one. */
export function forgetMarks(scope: string, round: Round): void {
  const key = keyOf(scope, round)
  keptMarks(key).value = NO_MARKS
  kept.delete(key)
  try {
    window.localStorage.removeItem(key)
  } catch {
    // A browser that lets nothing be stored has nothing to remove.
  }
}
