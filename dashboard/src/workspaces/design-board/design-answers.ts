/** What the design studio's worker answers on its operator's port. An answer that does not fit is not drawn. */

import { Schema, type WireSchema } from '../../lib/wire-schema'
import { CHECKS, type Check } from './design-flaws'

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

/** Where something lies on the page of a frame, in whole CSS pixels. */
export interface Spot {
  readonly x: number
  readonly y: number
  readonly width: number
  readonly height: number
}

/** A promise that every page is held to, and that this draft breaks. */
export interface Flaw {
  readonly check: Check
  /** Its places by frame. What is wrong with a page as a whole has none. */
  readonly at: Readonly<Record<string, readonly Spot[]>>
}

/** The places of changes in one frame: on the draft before, and on the one that was made from it. */
export interface Moved {
  readonly was: readonly Spot[]
  readonly is: readonly Spot[]
}

/** Where a draft looks otherwise than the one that it was made from, by frame. What only lies elsewhere now is not here. */
export interface Since {
  /** What the Keeper changed, and what followed from that. */
  readonly changed: Readonly<Record<string, Moved>>
  readonly unasked: Readonly<Record<string, Moved>>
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
  /** How many things there are to mend. Those that lie on the page are among the `flaws`. */
  readonly faults: number
  readonly flaws: readonly Flaw[]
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

/** A word at a place of a draft: `x` and `y` are whole CSS pixels of the page in that frame. */
export interface Word {
  readonly draft: number
  readonly frame: string
  readonly x: number
  readonly y: number
  readonly say: string
}

/** A word that the studio keeps. */
export interface Pin extends Word {
  readonly id: number
  /** The element that lies there, and the words on it. */
  readonly mark?: string
  readonly on?: string
  readonly at: number
}

export interface Card {
  readonly design: string
  readonly brief: string
  readonly owner: string
  readonly drafts: number
  readonly last: Draft
  /** The newest version that went out. */
  readonly release: string | null
  readonly at: number
}

export interface Release {
  readonly version: string
  readonly draft: number
  readonly kind: string
  readonly at: number
  readonly who: string
  /** The person who chose this draft, and in which round. `null` when nobody did. */
  readonly chosen: { readonly who: string; readonly round: number; readonly at: number } | null
  readonly tar: string
  readonly bytes: number
}

export interface FrontPage {
  readonly waiting: readonly Round[]
  readonly cards: Readonly<Record<string, Card>>
  readonly designs: readonly Card[]
  readonly next_offset?: number
}

export interface DesignPage {
  readonly design: string
  readonly brief: string
  readonly lang: string
  readonly frames: readonly string[]
  /** The Keeper that made it. */
  readonly owner: string
  /** The Keepers that a person let in. */
  readonly readers: readonly string[]
  readonly drafts: readonly Draft[]
  readonly rounds: readonly Round[]
  readonly pins: readonly Pin[]
  readonly releases: readonly Release[]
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

const SpotShape: WireSchema<Spot> = Schema.Struct({ x: Schema.Int, y: Schema.Int, width: FromOne, height: FromOne })

const FlawShape: WireSchema<Flaw> = Schema.Struct({
  check: Schema.Literal(...CHECKS),
  at: Schema.Record({ key: Schema.NonEmptyString, value: Schema.NonEmptyArray(SpotShape) }),
})

const MovedShape: WireSchema<Since['changed']> = Schema.Record({
  key: Schema.NonEmptyString, value: Schema.Struct({ was: Schema.Array(SpotShape), is: Schema.Array(SpotShape) }),
})
const SinceShape: WireSchema<Since> = Schema.Struct({ changed: MovedShape, unasked: MovedShape })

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
  flaws: Schema.Array(FlawShape),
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

const PinShape: WireSchema<Pin> = Schema.Struct({
  id: FromOne, draft: FromOne, frame: Schema.NonEmptyString, x: Schema.NonNegativeInt, y: Schema.NonNegativeInt,
  mark: Schema.optional(Schema.String), on: Schema.optional(Schema.String), say: Schema.String, at: Seconds,
})

const CardShape: WireSchema<Card> = Schema.Struct({
  design: Schema.NonEmptyString, brief: Schema.String, owner: Schema.String, drafts: FromOne, last: DraftShape,
  release: Schema.NullOr(Schema.NonEmptyString), at: Seconds,
})

const ReleaseShape: WireSchema<Release> = Schema.Struct({
  version: Schema.NonEmptyString, draft: FromOne, kind: Schema.String, at: Seconds, who: Schema.String,
  chosen: Schema.NullOr(Schema.Struct({ who: Schema.String, round: FromOne, at: Seconds })),
  tar: Sha, bytes: FromOne,
})

const FrontShape: WireSchema<FrontPage> = Schema.Struct({
  waiting: Schema.Array(RoundShape),
  cards: Schema.Record({ key: Schema.String, value: CardShape }),
  designs: Schema.Array(CardShape),
  next_offset: Offset,
})

const DesignShape: WireSchema<DesignPage> = Schema.Struct({
  design: Schema.NonEmptyString,
  brief: Schema.String,
  lang: Schema.String,
  frames: Schema.Array(Schema.NonEmptyString),
  owner: Schema.String,
  readers: Schema.Array(Schema.String),
  drafts: Schema.Array(DraftShape),
  rounds: Schema.Array(RoundShape),
  pins: Schema.Array(PinShape),
  releases: Schema.Array(ReleaseShape),
  next_offset: Offset,
})

const PieceShape: WireSchema<Piece> = Schema.Struct({
  sha: Sha, type: Schema.NonEmptyString, bytes: FromOne, from: Schema.NonNegativeInt,
  base64: Schema.NonEmptyString, next: Offset,
})

/** What the worker answers when a reading or an act is confirmed. */
export interface Results {
  readonly board: FrontPage
  readonly design: DesignPage
  readonly since: Since
  readonly picture: Piece
  readonly pin: Pin
  readonly unpin: null
  readonly reader: Pick<DesignPage, 'readers'>
}

export const readers: { readonly [K in keyof Results]: (raw: unknown) => Results[K] } = {
  board: Schema.decodeUnknownSync(FrontShape),
  design: Schema.decodeUnknownSync(DesignShape),
  since: Schema.decodeUnknownSync(SinceShape),
  picture: Schema.decodeUnknownSync(PieceShape),
  pin: Schema.decodeUnknownSync(PinShape),
  unpin: () => null,
  reader: Schema.decodeUnknownSync(Schema.Struct({ readers: Schema.Array(Schema.String) })),
}
