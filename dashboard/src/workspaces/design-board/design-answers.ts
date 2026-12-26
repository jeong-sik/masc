/** What the design studio's worker answers on its operator's port. An answer that does not fit is not drawn. */

import { Schema, type WireSchema } from '../../lib/wire-schema'

export const FACETS = ['colour', 'type', 'scale', 'space', 'shape', 'motion'] as const
export type Facet = (typeof FACETS)[number]

/** One frame of a drawn draft. `width` and `height` are the size of the page, in CSS pixels. */
export interface Shot {
  readonly frame: string
  readonly width: number
  readonly height: number
  /** The page as a person sees it, by the SHA-256 of its bytes. `glance` is the page folded for a model. */
  readonly picture: string
  readonly glance: string
}

export interface DraftPromise {
  readonly text: string
  /** For `not_measured` there was nothing to measure, and for `not_comparable` the numbers say nothing. */
  readonly verdict: 'kept' | 'broken' | 'not_measured' | 'not_comparable'
  readonly say: string
}

export interface Draft {
  readonly n: number
  readonly from: number | null
  /** The facets that came whole from another draft, with its address. */
  readonly took: Readonly<Partial<Record<Facet, string>>>
  /** The draft or release whose foundation it was given whole. */
  readonly wears: string | null
  readonly note: string
  readonly who: string
  readonly at: number
  /** `not_drawn` was tried in vain. `never_drawn` waits until a Keeper looks at the draft. */
  readonly state: 'drawn' | 'drawing' | 'not_drawn' | 'never_drawn'
  readonly why?: string
  readonly shots: readonly Shot[]
  readonly faults: number
  readonly report: readonly string[]
  readonly promises: readonly DraftPromise[]
}

/** The one answer to a question. */
export type Answer = {
  readonly because: readonly Facet[]
  readonly words: string
  readonly who: string
  readonly at: number
} & (
  | { readonly answer: 'this'; readonly draft: number }
  | { readonly answer: 'alike' | 'none' | 'words' }
)

export interface Round {
  readonly design: string
  readonly round: number
  /** The host's question that waits for the answer. */
  readonly ask: string
  readonly question: string
  /** The drafts as they lie before the person, in the order the lot gave them. */
  readonly order: readonly number[]
  /** The facets in which these drafts are not the same. */
  readonly differ: readonly Facet[]
  /** The pictures that were put before the person, by the number of the draft. */
  readonly shown: Readonly<Record<string, readonly Shot[]>>
  readonly who: string
  readonly at: number
  readonly answer: Answer | null
  /** Why the question was taken back. */
  readonly withdrawn: string | null
}

export interface Card {
  readonly design: string
  readonly brief: string
  readonly owner: string
  readonly drafts: number
  readonly last: Draft
  readonly releases: readonly string[]
  readonly at: number
}

export interface FrontPage {
  readonly waiting: readonly Round[]
  readonly cards: Readonly<Record<string, Card>>
  readonly designs: readonly Card[]
  readonly next_offset?: number
}

/** A run of a kept file's bytes, beginning at `from`. `bytes` is the length of the whole file. */
export interface Piece {
  readonly sha: string
  readonly type: string
  readonly bytes: number
  readonly from: number
  readonly base64: string
  readonly next?: number
}

const Sha = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const FromOne = Schema.Int.pipe(Schema.positive())
const Seconds = Schema.Finite.pipe(Schema.nonNegative())
const FacetWord = Schema.Literal(...FACETS)
const Offset = Schema.optional(FromOne)

const ShotShape: WireSchema<Shot> = Schema.Struct({
  frame: Schema.NonEmptyString, width: Schema.Positive, height: Schema.Positive, picture: Sha, glance: Sha,
})

const DraftShape: WireSchema<Draft> = Schema.Struct({
  n: FromOne,
  from: Schema.NullOr(FromOne),
  took: Schema.Record({ key: FacetWord, value: Schema.NonEmptyString }),
  wears: Schema.NullOr(Schema.NonEmptyString),
  note: Schema.String,
  who: Schema.String,
  at: Seconds,
  state: Schema.Literal('drawn', 'drawing', 'not_drawn', 'never_drawn'),
  why: Schema.optional(Schema.String),
  shots: Schema.Array(ShotShape),
  faults: Schema.NonNegativeInt,
  report: Schema.Array(Schema.String),
  promises: Schema.Array(Schema.Struct({
    text: Schema.String, verdict: Schema.Literal('kept', 'broken', 'not_measured', 'not_comparable'), say: Schema.String,
  })),
})

const answerRest = { because: Schema.Array(FacetWord), words: Schema.String, who: Schema.String, at: Seconds }
const AnswerShape: WireSchema<Answer> = Schema.Union(
  Schema.Struct({ answer: Schema.Literal('this'), draft: FromOne, ...answerRest }),
  Schema.Struct({ answer: Schema.Literal('alike', 'none', 'words'), ...answerRest }),
)

const RoundShape: WireSchema<Round> = Schema.Struct({
  design: Schema.NonEmptyString,
  round: FromOne,
  ask: Schema.NonEmptyString,
  question: Schema.String,
  order: Schema.NonEmptyArray(FromOne),
  differ: Schema.Array(FacetWord),
  shown: Schema.Record({ key: Schema.String, value: Schema.Array(ShotShape) }),
  who: Schema.String,
  at: Seconds,
  answer: Schema.NullOr(AnswerShape),
  withdrawn: Schema.NullOr(Schema.String),
}).pipe(Schema.filter<Round>(({ order, answer }) => answer?.answer !== 'this' || order.includes(answer.draft)
  || 'The answer names a draft that was not shown'))

const CardShape: WireSchema<Card> = Schema.Struct({
  design: Schema.NonEmptyString, brief: Schema.String, owner: Schema.String, drafts: FromOne, last: DraftShape,
  releases: Schema.Array(Schema.NonEmptyString), at: Seconds,
})

const FrontShape: WireSchema<FrontPage> = Schema.Struct({
  waiting: Schema.Array(RoundShape),
  cards: Schema.Record({ key: Schema.String, value: CardShape }),
  designs: Schema.Array(CardShape),
  next_offset: Offset,
})

const PieceShape: WireSchema<Piece> = Schema.Struct({
  sha: Sha, type: Schema.NonEmptyString, bytes: FromOne, from: Schema.NonNegativeInt,
  base64: Schema.NonEmptyString, next: Offset,
})

/** What each reading answers when it is confirmed. */
export interface Results {
  readonly board: FrontPage
  readonly picture: Piece
}

export const readers: { readonly [K in keyof Results]: (raw: unknown) => Results[K] } = {
  board: Schema.decodeUnknownSync(FrontShape),
  picture: Schema.decodeUnknownSync(PieceShape),
}
