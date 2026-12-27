// What the add-on asks of this program, and what it answers: one JSON object a
// line, each way. A question has an id of its own and answers come in any
// order. The program remembers nothing between two questions. A question names
// every text that it needs by the SHA-256 of its bytes, so asking again after a
// lost answer or a killed process is harmless. No answer names a file or a
// folder of this machine. What went wrong with one is written to stderr, for
// whoever runs this program.
//
// This side measures and never decides. It hands over every number that it
// found with the bound it is held to, also where all is well. Whether a promise
// is kept, whether a drawing has a fault, what of a change nobody asked for,
// which order the names are computed in, what a crossing takes and which number
// a draft gets is the add-on's to say.
import type { Sort } from './foundation.ts'
import type { Loss } from './loss.ts'
import type { Share } from './share.ts'

export const PROTOCOL = 3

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
export type CustomFontType = 'font/woff2' | 'font/ttf' | 'font/otf'
export interface CustomFont {
  readonly family: string
  readonly type: CustomFontType
  readonly bytes: Sha
  /** Single CSS weight (e.g. "400") or ascending range (e.g. "100 900"). When omitted, inferred from the font file. */
  readonly weight?: string
  readonly italic?: boolean
}

export interface Draft {
  readonly lang: string
  /** Left out for a page that decides everything in its own styles. */
  readonly foundation?: Foundation
  /** The names of the foundation, each after the names that it needs. */
  readonly order: readonly string[]
  /**
   * The page, or several: each element with `data-page="menu"` is one, and what
   * stands outside of them is on every one. The elements of a page have its name
   * in their marks, as `menu:e12`.
   *
   * A blank one is no page yet: then all that would draw it or look at it has a
   * specimen in its place, which shows what the foundation decides. It comes
   * from the lines of the foundation alone. Its elements have marks for `look`
   * and `place`, and cannot be read or edited.
   */
  readonly sheet: Sha
  readonly parts: readonly Piece[]
  readonly pictures: readonly Picture[]
  /** Uploaded custom/brand font assets resolved ahead of Google Fonts. */
  readonly fonts?: readonly CustomFont[]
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

/** Reads the sizes that a design is drawn at, as somebody wrote them. */
export interface ReadFrames { readonly ask: 'frames'; readonly frames: readonly string[] }

/** Which files the pages of a sheet leave as. Whoever took one into a site misses it when it is gone. */
export interface ReadPages { readonly ask: 'pages'; readonly sheet: Sha; readonly parts: readonly Piece[] }

/** The markup of an element of a sheet, or of one that a part draws there, such as e12/e3. */
export interface ReadElement { readonly ask: 'element'; readonly sheet: Sha; readonly parts: readonly Piece[]; readonly mark: string }

/** One change of the sheet or of a part. All of them are made, or none. */
export type SheetEdit =
  /** Exact text that stands once in `in`: an element such as e12, a part, or the whole sheet. */
  | { readonly in?: string; readonly old: string; readonly new: string }
  | { readonly put: string; readonly where: 'before' | 'after' | 'first' | 'last'; readonly of: string }
  | { readonly move: string; readonly where: 'before' | 'after' | 'first' | 'last'; readonly of: string }
  | { readonly remove: string }
/** Without an edit the texts come back as they are, and every mark stands for itself. */
export interface EditSheet { readonly ask: 'edit'; readonly sheet: Sha; readonly parts: readonly Piece[]; readonly edits: readonly SheetEdit[] }

/** Brings the fonts of a draft into the folder. No other question reaches the network. */
export interface FetchFonts { readonly ask: 'fonts'; readonly draft: Draft }

export interface DrawDraft {
  readonly ask: 'draw'
  readonly draft: Draft
  /** "390", "1440 dark", "1080x1350", or a medium by its name, such as "slide". Of a sheet with pages, each stands for all of them, and "share 1200x630" for one, which is drawn at no other size then. */
  readonly frames: readonly string[]
  /** What was asked for. When non-empty on a non-specimen page, concrete URLs, emails, phone numbers and currency prices on the page are checked against it. */
  readonly brief: string
}

/** What came out otherwise in the second of two drawings, and what each change hangs on. */
export interface Differ {
  readonly ask: 'differ'
  /** The facts of the frames that both were drawn at. Pages are held against each other also where only the picture of all of them is named. */
  readonly before: readonly Sha[]
  readonly after: readonly Sha[]
  /** The marks of elements that are in both, as [before, after]. Left out when the sheet was typed anew. */
  readonly marks?: readonly (readonly [string, string])[]
}

/** What lies at a place of a drawing that somebody pointed at. */
export interface Place { readonly ask: 'place'; readonly facts: Sha; readonly x: number; readonly y: number }
/** The same point as a pin, without leaving one. */
export interface Inspect { readonly ask: 'inspect'; readonly facts: Sha; readonly x: number; readonly y: number }

/** What a page looks like while something happens to one of its elements. */
export type State = 'hover' | 'focus' | 'pressed' | 'open' | 'checked' | 'disabled' | 'wrong'
/** What a page looks like with content that its author did not think of. */
export type Stress = 'long' | 'short' | 'empty' | 'many' | 'large'

/**
 * A page that something has happened to. `at` names the element that is in the
 * state or holds the other content; without it, that is all of what is shown.
 * There every box is checked, every field wrong, every button and field
 * disabled. The pointer, the focus or a press is on one element of each kind,
 * and of all that can open the first does.
 */
export type Case =
  | { readonly state: State; readonly at?: string }
  | { readonly stress: Stress; readonly at?: string }

/** A drawing, or a part of it at its own size or larger. Of `state`, `stress`, `moments` and `cases` one at a time. */
export interface Look {
  readonly ask: 'look'
  readonly draft: Draft
  /** Of a sheet with pages, one page at a time: "menu 390", or "390" with the mark of an element on that page. A selector needs the name, and finds what is on that page. */
  readonly frame: string
  /** An element: its mark, such as e12, or a selector, which stands for the first that it finds. Left out for the whole drawing. */
  readonly at?: string
  readonly scale: 1 | 2
  /** Puts the element into the state, or what in it can be so. Without one, an element of each kind on the page. */
  readonly state?: State
  /** Puts other content into the element, or into the whole page. */
  readonly stress?: Stress
  /** Up to 12 instants, in ms after the page has opened: how it stands at each of them, or how the element does. */
  readonly moments?: readonly number[]
  /** Up to 6: the drawing at rest, or the element, and beside it the same in each of these cases, all at one size. */
  readonly cases?: readonly Case[]
}

/** Drawings beside each other in one picture. */
export interface Beside { readonly ask: 'beside'; readonly cells: readonly { readonly label: string; readonly picture: Sha; readonly width: number; readonly height: number }[] }

/** The files of a release, in one tar. A foundation goes out without a page too, and with its specimen. */
export interface Carry {
  readonly ask: 'carry'
  readonly draft: Draft
  /** As `draw` answered them. */
  readonly pages: readonly DrawnPage[]
  readonly pictures: readonly { readonly frame: string; readonly picture: Sha }[]
  /** "slow-bread" and "1.0.0". */
  readonly name: string
  readonly version: string
  /** Where it came from and when somebody chose it, a line each, written by the add-on. */
  readonly story: readonly string[]
}

/** Reads a foundation off something that was made elsewhere, and off a picture the colours that one could begin with. */
export interface Lift {
  readonly ask: 'lift'
  readonly from: 'page' | 'css' | 'tokens' | 'tailwind' | 'design.md' | 'picture'
  readonly bytes: Sha
  /** What the foundation is called. */
  readonly name: string
  readonly lang: string
}

export type Question = Hello | ReadFoundation | ReadChanges | ReadFrames | ReadPages | ReadElement | EditSheet | FetchFonts | DrawDraft | Differ | Place | Inspect | Look | Beside | Carry | Lift
export type Ask = Question['ask']

// -- Answers. --

/** A page alone, with its fonts and pictures inside. That of a sheet that names no pages has no name. */
export interface DrawnPage { readonly name?: string; readonly page: Sha }

export interface Shown {
  /** Of a sheet with pages, "menu 390" is the picture of one, and "390" that of all of them side by side, each down to the end of its first screen. */
  readonly frame: string
  /** The page that it shows. Left out of a picture of all pages, and of a sheet that names none. */
  readonly page?: string
  /** In pixels of the page. A picture of several pages has its own. */
  readonly width: number
  readonly height: number
  /** Of a narrow frame it has more pixels than the page, up to two for each. */
  readonly picture: Sha
  /** The picture cut into columns, at a size that a model reads. */
  readonly glance: Sha
  /** The drawing in words. */
  readonly outline: Sha
  /** What `differ` compares and `place` looks into. */
  readonly facts: Sha
}

/** Something that was measured. Places with the same number and nothing to tell apart are one reading. */
export interface Reading {
  readonly value: Share
  /**
   * For whoever made the page, should the reading lie outside: `7.6% at 1440`,
   * `390: contrast 3.48, needs 4.5: "매일 아침" #8a7a60 on #f3ead7 at e14`.
   */
  readonly say: string
  /** Why its author wants it so. Such a reading breaks no promise, and is told on its own. */
  readonly meant?: string
}

/** A promise, and all that was measured for it. */
export interface Bound {
  /** `area(accent) <= 5%`, or in words when it is one that every design makes. */
  readonly text: string
  /** Where its line stands in the foundation. `house`: every design promises it, and no line says so. */
  readonly sort: Sort | 'house'
  /** One of the two is there, or both. */
  readonly low?: Share
  readonly high?: Share
  /** The worst first. Empty when the drawing has nothing to measure. */
  readonly readings: readonly Reading[]
}

export interface Drawn {
  /** In the order of the text. */
  readonly pages: readonly DrawnPage[]
  /** The pictures of all pages come before those of one. */
  readonly frames: readonly Shown[]
  /** The promises of the foundation in the order of their lines, then those that every design makes. Those about a page have no readings as long as there is none. */
  readonly bounds: readonly Bound[]
  /** What the draft refers to and is not there, a line each: a name without a value, a part, a picture. */
  readonly lacking: readonly string[]
  /** What is worth knowing and breaks nothing: first that there is no page yet, where that is so, then fonts, values written out instead of named, what was not looked at. */
  readonly notes: readonly string[]
  /** False when something that can come later was missing, such as a font. The add-on does not keep such an answer. */
  readonly whole: boolean
}

/** One thing that came out otherwise in a drawing, seen on its own. */
export interface Changed {
  /** `title.size` for a value, `e12 place` or `e12 colour` for an element, `e12 e14 left` for two that were in line. */
  readonly key: string
  /**
   * What it hangs on: names whose values it uses, elements that were edited to
   * make it so, and the keys of other changes that pushed it. A name whose value
   * changed is a change of its own, so that this leads all the way back.
   */
  readonly because: readonly string[]
  /** A whole line, frame included. */
  readonly say: string
}

/** Measurements from one drawing. No source, rule text, links or arbitrary attributes. */
export interface MeasuredElement {
  readonly mark: string
  readonly tag: string
  readonly label: string
  readonly part?: string
  readonly x: number
  readonly y: number
  readonly width: number
  readonly height: number
  readonly fill?: string
  readonly font?: {
    readonly family: string
    readonly size: number
    readonly weight: number
    readonly style?: string
    readonly ink?: string
  }
}

export interface Answers {
  readonly hello: { readonly engine: string } & (
    | { readonly browser: string; readonly none?: never }
    | { readonly browser?: never; readonly none: No }
  )
  readonly read: Foundation
  readonly changes: { readonly changes: readonly Change[] }
  /** Each as `Shown` names it, and its size, which is the name without that of a page. */
  readonly frames: { readonly frames: readonly { readonly name: string; readonly size: string }[] }
  /** Such as menu.html, in the order of the text. A sheet that names no pages is page.html, and a blank one is none. */
  readonly pages: { readonly files: readonly string[] }
  /** `in` is the part whose markup it is, when the sheet does not hold it itself. */
  readonly element: { readonly text: string; readonly in?: string }
  /**
   * `marks` are those of every element that is both in the text before and in
   * the one after, as [before, after]: of the sheet, and of each part that was
   * changed. In the other parts every mark stands for itself. `edited` are the
   * keys that `differ` will call what was written.
   */
  readonly edit: {
    readonly sheet: string
    readonly parts: readonly { readonly name: string; readonly text: string }[]
    readonly marks: readonly (readonly [string, string])[]
    readonly edited: readonly string[]
  }
  readonly fonts: { readonly missing: readonly { readonly family: string; readonly why: string }[] }
  readonly draw: Drawn
  readonly differ: { readonly changes: readonly Changed[]; /** What is the same to the pixel, a line each. */ readonly same: readonly string[] }
  /** Nothing is there on an empty ground. */
  readonly place: { readonly mark?: string; readonly say: string }
  /** From the outermost measured box to the element under the pointer, empty off the page content. Nothing is measured on a picture of several pages. */
  readonly inspect: { readonly path: readonly MeasuredElement[] }
  readonly look: { readonly picture: Sha; readonly width: number; readonly height: number; /** What is on the picture, a line each. */ readonly say: readonly string[] }
  readonly beside: { readonly picture: Sha; readonly width: number; readonly height: number }
  readonly carry: { readonly tar: Sha; readonly bytes: number; readonly files: readonly { readonly name: string; readonly bytes: number }[]; readonly lost: readonly Loss[] }
  /** A page gives a sheet too, whose own values have given way to the names of the foundation. */
  readonly lift: {
    /** A picture gives none. */
    readonly foundation?: string
    readonly sheet?: string
    /** What was found and what was not, in whole lines of 8,000 bytes together at most. A foundation that is longer is told here by its shared names and how the others begin. */
    readonly say: readonly string[]
    /** All that did not come along as it was, with every name. */
    readonly lost: readonly Loss[]
  }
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
  /** It went away, or was ended when a page had not been drawn for minutes, or this program ends. The same question may have an answer the next time. */
  | 'browser_ended'
  /** The page needs more work or memory than a drawing may take, and would need it again. */
  | 'too_heavy'
  /** No such element in the drawing. */
  | 'no_place'
  /** Kept bytes are gone or are not what their name says. */
  | 'bytes_differ'
  /** Something in this program is wrong. Its log says where. */
  | 'fault'

export interface No { readonly why: Why; /** For whoever asked, a line each. */ readonly say: readonly string[] }

export type Answer<A extends Ask = Ask> = { readonly id: number; readonly ok: Answers[A] } | { readonly id: number; readonly no: No }
