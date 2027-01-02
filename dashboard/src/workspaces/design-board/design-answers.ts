/** What the design studio's worker answers on its operator's port. An answer that does not fit is not drawn. */

import { Schema, type WireSchema } from '../../lib/wire-schema'
import { readFlowFile, readFlowIndex, readFlowSaved } from './design-flow'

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
  readonly render?: string
}

export interface DraftPromise {
  readonly text: string
  /** For `not_measured` there was nothing to measure, and for `not_comparable` the numbers say nothing. */
  readonly verdict: 'kept' | 'broken' | 'not_measured' | 'not_comparable'
  readonly say: string
}

export interface Draft {
  readonly n: number
  /** Operator-supplied, private to people and Keepers who can open this draft. */
  readonly implementation?: string
  readonly from: number | null
  /** The facets that came whole from another draft, with its address. */
  readonly took: Readonly<Partial<Record<Facet, string>>>
  /** The draft or release whose foundation it was given whole. */
  readonly wears: string | null
  readonly note: string
  readonly who: string
  readonly at: number
  /** `not_drawn` was tried in vain. Whatever else has no picture is `drawing`: the worker makes it by itself. */
  readonly state: 'drawn' | 'drawing' | 'not_drawn'
  readonly why?: string
  readonly shots: readonly Shot[]
  /** The page that these pictures show, with all that it needs inside, by the SHA-256 of its bytes. */
  readonly page?: string
  readonly faults: number
  readonly report: readonly string[]
  readonly promises: readonly DraftPromise[]
}

/** The one answer to a question. */
export type Answer = {
  readonly because: readonly Facet[]
  readonly words: string
  /** The account of whoever gave it. */
  readonly who: string | null
  readonly at: number
} & (
  | { readonly answer: 'this'; readonly draft: number }
  | { readonly answer: 'alike' | 'none' | 'words' }
)

const DECIDES = ['look', 'build', 'parts', 'words', 'ready'] as const

/** What the person decides in a round, and the line that says so above the question. */
export interface Decides {
  readonly what: (typeof DECIDES)[number]
  readonly say: string
}

export interface Round {
  readonly design: string
  readonly round: number
  /** The host's question that waits for the answer. */
  readonly ask: string
  readonly question: string
  /** `null` when it was asked before a round had such a word. */
  readonly decides: Decides | null
  /** Why the Keeper asks, in its own words. `null` when it did not say. */
  readonly because: string | null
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
  /** A position by itself does not identify a drawing. */
  readonly picture?: string
  /** The element that stood out when the word was left, by its mark. None where the board could not tell. */
  readonly picked?: string
  readonly x: number
  readonly y: number
  readonly say: string
}

/** A word that the studio keeps. */
export interface Pin extends Word {
  readonly id: number
  /** The Keeper that left it. A person did when nobody is named. */
  readonly who?: string
  /** The element that it is about, and the words on it. */
  readonly mark?: string
  readonly on?: string
  readonly at: number
}

export interface Card {
  readonly design: string
  /** What the design belongs to, once it was put anywhere. */
  readonly project?: string
  /** The design that its foundation came from, when that is another one. */
  readonly wears?: string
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
  readonly chosen: { readonly who: string | null; readonly round: number; readonly at: number } | null
  readonly tar: string
  readonly bytes: number
}

export interface FrontPage {
  readonly waiting: readonly Round[]
  readonly cards: Readonly<Record<string, Card>>
  readonly designs: readonly Card[]
  readonly next_offset?: number
}

/** What is told of the drawing of a draft: its pictures, or why there are none. */
export type Drawing = Pick<Draft, 'state' | 'why' | 'shots'>

/** What the designs of a project have in common, and the draft that stands for each of them. Nobody writes it down: the
 *  worker reads it off those drafts. */
export interface ProjectPage {
  readonly project: string
  /** The Keepers that come into every one of its designs. */
  readonly keepers: readonly string[]
  /** The draft goes on from the last one that a person chose, or is the newest. The design that was drawn last stands first. */
  readonly designs: readonly (Drawing & { readonly design: string; readonly draft: number })[]
  /** Each drawn as a specimen. The one that most designs wear stands first. */
  readonly foundations: readonly (Drawing & { readonly name: string; readonly about: string | null; readonly designs: readonly string[] })[]
  /** `alike`: it has the same markup in all of these designs. */
  readonly parts: readonly { readonly name: string; readonly designs: readonly string[]; readonly alike: boolean }[]
}

export interface DesignPage {
  readonly design: string
  readonly project?: string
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

/** Why there is nothing of a file. */
export interface Unread {
  readonly sha: string
  readonly say: string
}

export type MixTokenOrigin = 'base' | 'taken' | 'amended'

export interface MixParentPin {
  readonly design: string
  readonly draft: number
  readonly render: string
}

export interface MixTokenLine {
  readonly name: string
  readonly facet: Facet | null
  readonly value: string
  readonly dark: string | null
  readonly because: string | null
  readonly deps: readonly string[]
  readonly written: string
  readonly origin: MixTokenOrigin
  readonly post_take_value: string
  readonly post_take_dark: string | null
}

export interface MixPromiseLine {
  readonly key: string
  readonly facet: Facet | null
  readonly text: string
  readonly because: string | null
  readonly deps: readonly string[]
}

export interface FoundationView {
  readonly design: string
  readonly draft: number
  readonly render: string
  readonly name: string
  readonly about: string | null
  readonly lines: readonly MixTokenLine[]
  readonly promises: readonly MixPromiseLine[]
  readonly order: readonly string[]
}

export interface MixPreview {
  readonly design: string
  readonly base: MixParentPin
  readonly donor: MixParentPin | null
  readonly facets: readonly Facet[]
  readonly lines: readonly MixTokenLine[]
  readonly promises: readonly MixPromiseLine[]
  readonly order: readonly string[]
  readonly pulled_deps: readonly string[]
  readonly changed_names: readonly string[]
  readonly stayed_names: readonly string[]
  readonly took: Readonly<Partial<Record<Facet, string>>>
  readonly text: string
}

export interface MixApplied {
  readonly draft: number
  readonly from: number
  readonly took: Readonly<Partial<Record<Facet, string>>>
  readonly state: 'drawn' | 'drawing' | 'not_drawn'
}

const Sha = Schema.String.pipe(Schema.pattern(/^[0-9a-f]{64}$/))
const FromOne = Schema.Int.pipe(Schema.positive())
const Seconds = Schema.Finite.pipe(Schema.nonNegative())
const FacetWord = Schema.Literal(...FACETS)
const Offset = Schema.optional(FromOne)

const ShotShape: WireSchema<Shot> = Schema.Struct({
  frame: Schema.NonEmptyString, width: Schema.Positive, height: Schema.Positive, picture: Sha, glance: Sha, render: Schema.optional(Sha),
})

const drawing = {
  state: Schema.Literal('drawn', 'drawing', 'not_drawn'), why: Schema.optional(Schema.String), shots: Schema.Array(ShotShape),
}
const DraftShape: WireSchema<Draft> = Schema.Struct({
  n: FromOne,
  implementation: Schema.optional(Schema.NonEmptyString),
  from: Schema.NullOr(FromOne),
  took: Schema.Record({ key: FacetWord, value: Schema.NonEmptyString }),
  wears: Schema.NullOr(Schema.NonEmptyString),
  note: Schema.String,
  who: Schema.String,
  at: Seconds,
  ...drawing,
  page: Schema.optional(Sha),
  faults: Schema.NonNegativeInt,
  report: Schema.Array(Schema.String),
  promises: Schema.Array(Schema.Struct({
    text: Schema.String, verdict: Schema.Literal('kept', 'broken', 'not_measured', 'not_comparable'), say: Schema.String,
  })),
})

const answerRest = { because: Schema.Array(FacetWord), words: Schema.String, who: Schema.NullOr(Schema.String), at: Seconds }
const AnswerShape: WireSchema<Answer> = Schema.Union(
  Schema.Struct({ answer: Schema.Literal('this'), draft: FromOne, ...answerRest }),
  Schema.Struct({ answer: Schema.Literal('alike', 'none', 'words'), ...answerRest }),
)

const RoundShape: WireSchema<Round> = Schema.Struct({
  design: Schema.NonEmptyString,
  round: FromOne,
  ask: Schema.NonEmptyString,
  question: Schema.String,
  decides: Schema.NullOr(Schema.Struct({ what: Schema.Literal(...DECIDES), say: Schema.NonEmptyString })),
  because: Schema.NullOr(Schema.NonEmptyString),
  order: Schema.NonEmptyArray(FromOne),
  differ: Schema.Array(FacetWord),
  shown: Schema.Record({ key: Schema.String, value: Schema.Array(ShotShape) }),
  who: Schema.String,
  at: Seconds,
  answer: Schema.NullOr(AnswerShape),
  withdrawn: Schema.NullOr(Schema.String),
}).pipe(Schema.filter<Round>(({ order, answer }) => answer?.answer !== 'this' || order.includes(answer.draft)
  || 'The answer names a draft that was not shown'))

const wordFields = {
  draft: FromOne, frame: Schema.NonEmptyString, picture: Schema.optional(Sha), picked: Schema.optional(Schema.NonEmptyString),
  x: Schema.NonNegativeInt, y: Schema.NonNegativeInt, say: Schema.String,
}
export const readWord = Schema.decodeUnknownSync(Schema.Struct(wordFields))

const PinShape: WireSchema<Pin> = Schema.Struct({
  ...wordFields, id: FromOne, who: Schema.optional(Schema.NonEmptyString),
  mark: Schema.optional(Schema.String), on: Schema.optional(Schema.String), at: Seconds,
})

const CardShape: WireSchema<Card> = Schema.Struct({
  design: Schema.NonEmptyString, project: Schema.optional(Schema.NonEmptyString), wears: Schema.optional(Schema.NonEmptyString),
  brief: Schema.String, owner: Schema.String, drafts: FromOne, last: DraftShape,
  release: Schema.NullOr(Schema.NonEmptyString), at: Seconds,
})

const ReleaseShape: WireSchema<Release> = Schema.Struct({
  version: Schema.NonEmptyString, draft: FromOne, kind: Schema.String, at: Seconds, who: Schema.String,
  chosen: Schema.NullOr(Schema.Struct({ who: Schema.NullOr(Schema.String), round: FromOne, at: Seconds })),
  tar: Sha, bytes: FromOne,
})

const FrontShape: WireSchema<FrontPage> = Schema.Struct({
  waiting: Schema.Array(RoundShape),
  cards: Schema.Record({ key: Schema.String, value: CardShape }),
  designs: Schema.Array(CardShape),
  next_offset: Offset,
})

const DesignNames = Schema.Array(Schema.NonEmptyString)
const ProjectShape: WireSchema<ProjectPage> = Schema.Struct({
  project: Schema.NonEmptyString,
  keepers: Schema.Array(Schema.String),
  designs: Schema.Array(Schema.Struct({ design: Schema.NonEmptyString, draft: FromOne, ...drawing })),
  foundations: Schema.Array(Schema.Struct({
    name: Schema.NonEmptyString, about: Schema.NullOr(Schema.String), designs: DesignNames, ...drawing,
  })),
  parts: Schema.Array(Schema.Struct({ name: Schema.NonEmptyString, designs: DesignNames, alike: Schema.Boolean })),
})

const DesignShape: WireSchema<DesignPage> = Schema.Struct({
  design: Schema.NonEmptyString,
  project: Schema.optional(Schema.NonEmptyString),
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

// The names that the design engine can write inside the release folder.
const ReleasedPath = Schema.String.pipe(Schema.pattern(/^[\w-][\w.-]*(?:\/[\w-][\w.-]*)*$/))
const ReleasedFileShape = Schema.Struct({
  path: ReleasedPath,
  from: FromOne, bytes: Schema.NonNegativeInt, sha: Sha, text: Schema.Boolean,
})
export type ReleasedFile = typeof ReleasedFileShape.Type
const since = { name: Schema.NonEmptyString, from: Schema.NonEmptyString }
/** How to begin with one kind of the code. */
const StartShape = Schema.Struct({
  kit: Schema.Literal('web', 'react', 'swiftui', 'compose', 'react-native', 'flutter', 'other'),
  /** What has to be there, each from that version on. Either of the two is enough where there is an `or`. */
  needs: Schema.Array(Schema.Struct({ ...since, or: Schema.optional(Schema.Struct(since)) })),
  /** The file to read first. */
  opens: ReleasedPath,
  writes: Schema.Array(Schema.Struct({
    /** The file that the lines are for, or else where they go or run. */
    at: Schema.Union(
      Schema.Struct({ file: Schema.NonEmptyString }),
      Schema.Literal('start', 'page', 'address', 'part', 'shell', 'shell-without-expo'),
    ),
    language: Schema.NonEmptyString, code: Schema.NonEmptyString,
  })),
  /** The files that it needs. */
  takes: Schema.NonEmptyArray(ReleasedPath),
})
export type Start = typeof StartShape.Type
const StartsShape = Schema.Array(StartShape)
const packed = { tar: Sha, bytes: FromOne, files: Schema.NonEmptyArray(ReleasedFileShape) }
/** What a tar has in it, and how to begin with that. */
const CodeShape = Schema.Struct({ ...packed, begin: Schema.optional(StartsShape) })
export type Code = typeof CodeShape.Type
const readReleased = Schema.decodeUnknownSync(Schema.Struct({ ...packed, begin: Schema.optional(Schema.Unknown) }))
const readStarts = Schema.decodeUnknownResult(StartsShape)
/** A release stays as it went out. One of another time says how to begin in words that are not known here, or not at all. */
function readRelease(raw: unknown): Code {
  const { begin, ...code } = readReleased(raw)
  const starts = readStarts(begin)
  return starts.ok ? { ...code, begin: starts.value } : code
}
/** There is none yet while the studio packs it. */
const DraftCodeShape = Schema.Struct({ code: Schema.NullOr(CodeShape) })

const PieceShape: WireSchema<Piece> = Schema.Struct({
  sha: Sha, type: Schema.NonEmptyString, bytes: FromOne, from: Schema.NonNegativeInt,
  base64: Schema.NonEmptyString, next: Offset,
})
const UnreadShape: WireSchema<Unread> = Schema.Struct({ sha: Sha, say: Schema.NonEmptyString })

// Only these two patterns and measured hex colours can reach a swatch.
const Paint = Schema.String.pipe(Schema.pattern(/^(?:#[0-9a-f]{6}(?:[0-9a-f]{2})?|gradient|picture)$/i))
const Length = Schema.Finite.pipe(Schema.nonNegative())
const Along = Schema.Literal('row', 'column', 'grid')
/** What decides a side of an element: its own number, what it holds, the room that it lies in, or a share of the room that is left. */
const Side = Schema.Literal('fixed', 'hug', 'fill', 'share')
/** At the top, the right, the bottom and the left. */
const Pads = Schema.declare((input): input is readonly [number, number, number, number] =>
  Array.isArray(input) && input.length === 4 && input.every(Number.isFinite))
/** How an element takes the room that it has. A line of a text has no sides of its own, and `among` says what sets it beside others. */
const RoomShape = Schema.Struct({
  width: Schema.optional(Side), height: Schema.optional(Side), free: Schema.optional(Schema.Boolean), among: Schema.optional(Along),
  pads: Schema.optional(Pads), radius: Schema.optional(Length), opacity: Schema.optional(Schema.Finite.pipe(Schema.between(0, 1))),
  sets: Schema.optional(Schema.Struct({ as: Along, gap: Length })),
})
const ElementShape = Schema.Struct({
  mark: Schema.NonEmptyString, tag: Schema.NonEmptyString, label: Schema.String, part: Schema.optional(Schema.NonEmptyString),
  around: Schema.optional(Schema.NonNegativeInt),
  x: Schema.Finite, y: Schema.Finite, width: Length, height: Length, fill: Schema.optional(Paint),
  /** The name that the foundation has for its ground, when it wears that one. */
  ground: Schema.optional(Schema.NonEmptyString),
  font: Schema.optional(Schema.Struct({
    family: Schema.NonEmptyString, size: Length, weight: Length, style: Schema.optional(Schema.NonEmptyString),
    ink: Schema.optional(Paint),
    named: Schema.optional(Schema.Struct({ size: Schema.optional(Schema.NonEmptyString), ink: Schema.optional(Schema.NonEmptyString) })),
    lead: Schema.optional(Length), tracking: Schema.optional(Schema.Finite), align: Schema.optional(Schema.NonEmptyString),
  })),
  room: Schema.optional(RoomShape),
})
/** `around` is the place in the list of the box that this one lies in. */
export type MeasuredElement = typeof ElementShape.Type
const measuredFields = {
  // An element comes after what it lies in, so that the way outwards has an end.
  elements: Schema.Array(ElementShape).pipe(Schema.filter<readonly MeasuredElement[]>(elements =>
    elements.every(({ around }, place) => around === undefined || around < place) || 'an element comes before what it lies in')),
  /** What the foundation has for whoever changes an element. */
  colours: Schema.Array(Schema.Struct({ name: Schema.NonEmptyString, is: Schema.String.pipe(Schema.pattern(/^#[0-9a-f]{6}(?:[0-9a-f]{2})?$/i)) })),
  sizes: Schema.Array(Schema.Struct({ name: Schema.NonEmptyString, px: Length })),
}
const MeasuredShape = Schema.Struct(measuredFields)
/** A draft as it would be with what a person changes in it, before anybody keeps that. */
const TriedShape = Schema.Struct({ ...measuredFields, picture: Sha, width: Schema.Positive, height: Schema.Positive })
const KeptByHandShape = Schema.Struct({ draft: FromOne, from: FromOne, state: Schema.Literal('drawn', 'drawing', 'not_drawn') })
const SourceLinks = Schema.Struct({
  revision: Schema.NonNegativeInt,
  view: Schema.optional(Schema.NonEmptyString),
  behavior: Schema.optional(Schema.NonEmptyString),
})
export type SourceSnapshot = typeof SourceLinks.Type
export type ElementSources = Omit<SourceSnapshot, 'revision'>

const Lines = Schema.Array(Schema.String)
const CaseResult = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('measured'), lines: Lines, picture: Sha }),
  Schema.Struct({ kind: Schema.Literal('missing', 'failed'), lines: Lines }),
)
const Difference = Schema.Union(
  Schema.Struct({ changes: Lines, same: Lines }),
  Schema.Struct({ asked: Lines, followed: Lines, unasked: Lines, same: Lines }),
)

const MixOriginWord = Schema.Literal('base', 'taken', 'amended')

const MixParentPinShape: WireSchema<MixParentPin> = Schema.Struct({
  design: Schema.NonEmptyString,
  draft: FromOne,
  render: Schema.NonEmptyString,
})

const MixTokenLineShape: WireSchema<MixTokenLine> = Schema.Struct({
  name: Schema.NonEmptyString,
  facet: Schema.NullOr(FacetWord),
  value: Schema.String,
  dark: Schema.NullOr(Schema.String),
  because: Schema.NullOr(Schema.String),
  deps: Schema.Array(Schema.NonEmptyString),
  written: Schema.String,
  origin: MixOriginWord,
  post_take_value: Schema.String,
  post_take_dark: Schema.NullOr(Schema.String),
})

const MixPromiseLineShape: WireSchema<MixPromiseLine> = Schema.Struct({
  key: Schema.NonEmptyString,
  facet: Schema.NullOr(FacetWord),
  text: Schema.String,
  because: Schema.NullOr(Schema.String),
  deps: Schema.Array(Schema.NonEmptyString),
})

const FoundationShape: WireSchema<FoundationView> = Schema.Struct({
  design: Schema.NonEmptyString,
  draft: FromOne,
  render: Schema.NonEmptyString,
  name: Schema.NonEmptyString,
  about: Schema.NullOr(Schema.String),
  lines: Schema.Array(MixTokenLineShape),
  promises: Schema.Array(MixPromiseLineShape),
  order: Schema.Array(Schema.NonEmptyString),
})

const MixPreviewShape: WireSchema<MixPreview> = Schema.Struct({
  design: Schema.NonEmptyString,
  base: MixParentPinShape,
  donor: Schema.NullOr(MixParentPinShape),
  facets: Schema.Array(FacetWord),
  lines: Schema.Array(MixTokenLineShape),
  promises: Schema.Array(MixPromiseLineShape),
  order: Schema.Array(Schema.NonEmptyString),
  pulled_deps: Schema.Array(Schema.NonEmptyString),
  changed_names: Schema.Array(Schema.NonEmptyString),
  stayed_names: Schema.Array(Schema.NonEmptyString),
  took: Schema.Record({ key: FacetWord, value: Schema.NonEmptyString }),
  text: Schema.String,
})

const MixAppliedShape: WireSchema<MixApplied> = Schema.Struct({
  draft: FromOne,
  from: FromOne,
  took: Schema.Record({ key: FacetWord, value: Schema.NonEmptyString }),
  state: Schema.Literal('drawn', 'drawing', 'not_drawn'),
})

/** What the worker answers when a reading or an act is confirmed. */
export interface Results {
  readonly flows: ReturnType<typeof readFlowIndex>
  readonly flow: ReturnType<typeof readFlowFile>
  readonly save_flow: ReturnType<typeof readFlowSaved>
  readonly board: FrontPage
  readonly project: ProjectPage
  readonly design: DesignPage
  readonly release_files: Code
  readonly code: typeof DraftCodeShape.Type
  /** Those of them that had room in one answer. The first that was asked for always has. */
  readonly pictures: { readonly pictures: readonly (Piece | Unread)[] }
  readonly page: Piece
  readonly elements: typeof MeasuredShape.Type
  readonly element_sources: SourceSnapshot
  readonly compare: typeof Difference.Type
  readonly foundation: FoundationView
  readonly mix_preview: MixPreview
  readonly mix_apply: MixApplied
  readonly hand_preview: typeof TriedShape.Type
  readonly hand_apply: typeof KeptByHandShape.Type
  readonly check_case: typeof CaseResult.Type
  readonly pin: Pin
  readonly unpin: null
  readonly implementation: null
  readonly unlink_implementation: null
  readonly set_element_sources: SourceSnapshot
  readonly reader: Pick<DesignPage, 'readers'>
  readonly let_in: Pick<ProjectPage, 'keepers'>
  readonly arrange: null
}

export const readers: { readonly [K in keyof Results]: (raw: unknown) => Results[K] } = {
  flows: readFlowIndex,
  flow: readFlowFile,
  save_flow: readFlowSaved,
  board: Schema.decodeUnknownSync(FrontShape),
  project: Schema.decodeUnknownSync(ProjectShape),
  design: Schema.decodeUnknownSync(DesignShape),
  release_files: readRelease,
  code: Schema.decodeUnknownSync(DraftCodeShape),
  pictures: Schema.decodeUnknownSync(Schema.Struct({ pictures: Schema.Array(Schema.Union(PieceShape, UnreadShape)) })),
  page: Schema.decodeUnknownSync(PieceShape),
  elements: Schema.decodeUnknownSync(MeasuredShape),
  element_sources: Schema.decodeUnknownSync(SourceLinks),
  compare: Schema.decodeUnknownSync(Difference),
  foundation: Schema.decodeUnknownSync(FoundationShape),
  mix_preview: Schema.decodeUnknownSync(MixPreviewShape),
  mix_apply: Schema.decodeUnknownSync(MixAppliedShape),
  hand_preview: Schema.decodeUnknownSync(TriedShape),
  hand_apply: Schema.decodeUnknownSync(KeptByHandShape),
  check_case: Schema.decodeUnknownSync(CaseResult),
  pin: Schema.decodeUnknownSync(PinShape),
  unpin: () => null,
  implementation: () => null,
  unlink_implementation: () => null,
  set_element_sources: Schema.decodeUnknownSync(SourceLinks),
  reader: Schema.decodeUnknownSync(Schema.Struct({ readers: Schema.Array(Schema.String) })),
  let_in: Schema.decodeUnknownSync(Schema.Struct({ keepers: Schema.Array(Schema.String) })),
  arrange: () => null,
}
