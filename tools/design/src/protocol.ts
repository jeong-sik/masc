// What the add-on asks of this program, and what it answers: one JSON object a
// line, each way. A question has an id of its own and answers come in any
// order. The program remembers nothing between two questions. A question names
// every text that it needs by the SHA-256 of its bytes, so asking again after a
// lost answer or a killed process is harmless.
//
// This side measures and never decides. It hands over whole numbers with their
// bounds; whether a promise is kept, which order the names are computed in,
// what a crossing takes and which number a draft gets is the add-on's to say.
import type { Sort } from './foundation.ts'
import type { Loss } from './loss.ts'

export const PROTOCOL = 1

/** The SHA-256 of some bytes, in 64 small hex digits. */
export type Sha = string

// -- What a draft is made of. --

export interface Line {
  /** The name that it decides, or what a promise is about: `keep contrast(ink, paper)`. */
  readonly key: string
  readonly sort: Sort
  /** Names that have to have a value before this one. */
  readonly needs: readonly string[]
  /** The whole line as it was written, without its indent. */
  readonly text: string
  /** Why it cannot be read. A draft that holds such a line is kept and not drawn. */
  readonly wrong?: string
}

export interface Foundation {
  readonly name: string
  readonly about?: string
  readonly lines: readonly Line[]
}

export interface Piece { readonly name: string; readonly text: Sha }
export interface Picture { readonly name: string; readonly type: string; readonly bytes: Sha }

export interface Draft {
  readonly lang: string
  /** Left out for a page that decides everything in its own styles. */
  readonly foundation?: Foundation
  /** The names of the foundation, each after the names that it needs. */
  readonly order: readonly string[]
  readonly sheet: Sha
  readonly parts: readonly Piece[]
  readonly pictures: readonly Picture[]
}

// -- Questions. --

export interface Hello {
  readonly ask: 'hello'
  readonly protocol: number
  /** Whole paths. The add-on writes `kept`, this program writes the others. */
  readonly kept: string
  readonly drawn: string
  readonly fonts: string
  readonly browser?: string
}

/** Reads a whole foundation. */
export interface ReadFoundation { readonly ask: 'read'; readonly text: string }

/**
 * Reads the lines that change a foundation: `name = value` decides a name or
 * decides it anew, `drop name` and `drop keep sizes` take a line out. A new
 * name stands under a heading, as in a foundation.
 */
export interface ReadChanges { readonly ask: 'changes'; readonly text: string; readonly known: readonly { readonly key: string; readonly sort: Sort }[] }
export type Change = { readonly set: Line } | { readonly drop: string }

/** One change of the sheet or of a part. All of them are made, or none. */
export type SheetEdit =
  /** Exact text that stands once in `in`: an element such as e12, a part, or the whole sheet. */
  | { readonly in?: string; readonly old: string; readonly new: string }
  | { readonly put: string; readonly where: 'before' | 'after' | 'first' | 'last'; readonly of: string }
  | { readonly move: string; readonly where: 'before' | 'after' | 'first' | 'last'; readonly of: string }
  | { readonly remove: string }
export interface EditSheet { readonly ask: 'edit'; readonly sheet: Sha; readonly parts: readonly Piece[]; readonly edits: readonly SheetEdit[] }

/** Brings the fonts of a draft into the folder. No other question reaches the network. */
export interface FetchFonts { readonly ask: 'fonts'; readonly draft: Draft }

export interface DrawDraft {
  readonly ask: 'draw'
  readonly draft: Draft
  /** "390", "1440 dark", "1080x1350", or a medium by its name, such as "slide". */
  readonly frames: readonly string[]
  /** What the page says and this does not is told. */
  readonly brief: string
}

/** What a change did to the drawing, in the words that it was made with. */
export interface Differ {
  readonly ask: 'differ'
  readonly before: readonly Sha[]
  readonly after: readonly Sha[]
  /** The marks of elements that are in both, as [before, after]. Left out when the sheet was typed anew. */
  readonly marks?: readonly (readonly [string, string])[]
  /** Names whose lines were changed, and marks of elements that were edited, as they are called after the change. */
  readonly named: readonly string[]
  readonly edited: readonly string[]
}

/** What a page looks like while something happens to one of its elements. */
export type State = 'hover' | 'focus' | 'pressed' | 'open' | 'checked' | 'disabled' | 'wrong'
/** What a page looks like with content that its author did not think of. */
export type Stress = 'long' | 'short' | 'empty' | 'many' | 'large'

/** A drawing, or a part of it at its own size or larger. */
export interface Look {
  readonly ask: 'look'
  readonly draft: Draft
  readonly frame: string
  /** An element such as e12. Left out for the whole drawing. */
  readonly at?: string
  readonly scale: 1 | 2
  readonly state?: State
  readonly stress?: Stress
  /** Milliseconds after the page has opened. Several make a strip. Left out for the page at rest. */
  readonly moments?: readonly number[]
}

/** Drawings beside each other in one picture. */
export interface Beside { readonly ask: 'beside'; readonly cells: readonly { readonly label: string; readonly picture: Sha; readonly width: number; readonly height: number }[] }

/** The files of a release, in one tar. */
export interface Carry {
  readonly ask: 'carry'
  readonly draft: Draft
  readonly page: Sha
  readonly pictures: readonly { readonly frame: string; readonly picture: Sha }[]
  /** "slow-bread" and "1.0.0". */
  readonly name: string
  readonly version: string
  /** Where it came from and who chose it, a line each, written by the add-on. */
  readonly story: readonly string[]
}

/** Reads a foundation off something that was made elsewhere. */
export interface Lift {
  readonly ask: 'lift'
  readonly from: 'page' | 'css' | 'tokens' | 'tailwind' | 'design.md' | 'picture'
  readonly bytes: Sha
  /** What the foundation is called. */
  readonly name: string
  readonly lang: string
}

export type Question = Hello | ReadFoundation | ReadChanges | EditSheet | FetchFonts | DrawDraft | Differ | Look | Beside | Carry | Lift
export type Ask = Question['ask']

// -- Answers. --

export interface Shown {
  readonly frame: string
  readonly width: number
  readonly height: number
  readonly picture: Sha
  /** The picture cut into columns, at a size that a model reads. */
  readonly glance: Sha
  /** The drawing in words. */
  readonly outline: Sha
  /** What `differ` compares. */
  readonly facts: Sha
}

export interface Bound {
  /** `area(accent) <= 5%` */
  readonly text: string
  readonly sort: Sort
  /** In whole steps, as the readings are. Left out where there is no bound on that side. */
  readonly low?: number
  readonly high?: number
  /** One for each frame where the drawing has something to measure. */
  readonly readings: readonly { readonly steps: number; /** "7.6% at 1440" */ readonly say: string }[]
}

export interface Drawn {
  /** The page alone, with its fonts and pictures inside. */
  readonly page: Sha
  readonly frames: readonly Shown[]
  readonly bounds: readonly Bound[]
  /** Lines for whoever made it: what is wrong, then what is worth knowing. */
  readonly report: readonly string[]
  readonly faults: number
  /** False when something that can come later was missing, such as a font. The add-on does not keep such an answer. */
  readonly whole: boolean
}

export interface Answers {
  readonly hello: { readonly engine: string; readonly browser?: string; /** Why there is none. */ readonly none?: string }
  readonly read: Foundation
  readonly changes: { readonly changes: readonly Change[] }
  readonly edit: { readonly sheet: string; readonly parts: readonly { readonly name: string; readonly text: string }[]; readonly marks: readonly (readonly [string, string])[]; readonly edited: readonly string[] }
  readonly fonts: { readonly missing: readonly { readonly family: string; readonly why: string }[] }
  readonly draw: Drawn
  readonly differ: { readonly say: readonly string[] }
  readonly look: { readonly picture: Sha; readonly width: number; readonly height: number; /** What is on the picture, a line each. */ readonly say: readonly string[] }
  readonly beside: { readonly picture: Sha; readonly width: number; readonly height: number }
  readonly carry: { readonly tar: Sha; readonly bytes: number; readonly files: readonly { readonly name: string; readonly bytes: number }[]; readonly lost: readonly Loss[] }
  /** A page gives a sheet too, whose own values have given way to the names of the foundation. */
  readonly lift: { readonly foundation: string; readonly sheet?: string; readonly lost: readonly Loss[] }
}

/** Why a question has no answer. A word outside this list means that the two sides are of different builds. */
export type Why =
  /** The question is not one of these. */
  | 'bad_question'
  /** A text cannot be read as what it should be. */
  | 'unreadable'
  /** An edit names something that is not there, or not once. */
  | 'not_applied'
  /** Names have values that do not go together, such as the mix of a colour and a length. */
  | 'unsettled'
  | 'no_browser'
  | 'browser_ended'
  /** No such element in the drawing. */
  | 'no_place'
  /** Kept bytes are gone or are not what their name says. */
  | 'bytes_differ'

export interface No { readonly why: Why; /** For whoever asked, a line each. */ readonly say: readonly string[] }

export type Answer<A extends Ask = Ask> = { readonly id: number; readonly ok: Answers[A] } | { readonly id: number; readonly no: No }
