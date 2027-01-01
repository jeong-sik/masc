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

export const PROTOCOL = 4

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
  /** Why it cannot be read. A draft with such a name is kept and not drawn. Such a promise is told of in `Drawn.lacking`. */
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
   * The page. A blank one is no page yet: then all that would draw it or look
   * at it has a specimen in its place, which shows what the foundation decides.
   * It comes from the lines of the foundation alone. Its elements have marks
   * for `look` and `place`, and cannot be read or edited.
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

/** The markup of an element of a sheet, or of one that a part draws there, such as e12/e3. */
export interface ReadElement { readonly ask: 'element'; readonly sheet: Sha; readonly parts: readonly Piece[]; readonly mark: string }

/** In px: top, right, bottom, left. */
export type Sides = readonly [top: number, right: number, bottom: number, left: number]
/** So many px, as much as what it holds needs, or all that there is for it where it stands. */
export type Extent = number | 'hug' | 'fill'

/** The screens from so many px on, and those below so many. */
export interface Widths { readonly from?: number; readonly below?: number }

/**
 * What a person gives an element by hand. A colour is a name of the foundation
 * or `#1a2b3c`, and a size of letters is such a name or a number of px.
 */
export interface Given {
  /** So many px from where it lies. What is around it stays where it is. */
  readonly moved?: { readonly x: number; readonly y: number }
  readonly width?: Extent
  readonly height?: Extent
  /** Between its edge and what it holds. */
  readonly pads?: Sides
  /** In px, between the things that it sets in a row, a column or a grid. */
  readonly gap?: number
  readonly radius?: number
  /** From 0 to 1. */
  readonly opacity?: number
  readonly ground?: string
  readonly ink?: string
  readonly size?: string | number
  readonly weight?: number
  /** The height of its lines, by the size of its letters. */
  readonly lead?: number
  /** Between its letters, in em. */
  readonly tracking?: number
  readonly align?: 'start' | 'center' | 'end'
}

/** One change of the sheet or of a part. All of them are made, or none. */
export type SheetEdit =
  /** Exact text that stands once in `in`: an element such as e12, a part, or the whole sheet. */
  | { readonly in?: string; readonly old: string; readonly new: string }
  | { readonly put: string; readonly where: 'before' | 'after' | 'first' | 'last'; readonly of: string }
  | { readonly move: string; readonly where: 'before' | 'after' | 'first' | 'last'; readonly of: string }
  | { readonly remove: string }
  /**
   * `of` is a mark of the drawing. Where a part stands, that place of it alone is given this, or the part itself with `every`.
   * What lies inside a part is the same at every place of it. It holds on all screens, or on some widths `only`.
   * `facts` are those of the drawing that the person had before them: how a thing is moved or widened depends on how it lies.
   */
  | { readonly give: Given; readonly of: string; readonly facts: Sha; readonly every?: true; readonly only?: Widths }
/** Without an edit the texts come back as they are, and every mark stands for itself. */
export interface EditSheet {
  readonly ask: 'edit'
  readonly sheet: Sha
  readonly parts: readonly Piece[]
  readonly edits: readonly SheetEdit[]
  /**
   * The foundation of the page, for a refusal alone: an edit that names 18px
   * where the page has var(--lead-size) is told of that text. Left out where
   * there is none, and where its names cannot be put in order.
   */
  readonly decided?: Required<Pick<Draft, 'foundation' | 'order'>>
}

/** What the page comes to at one frame with these changes. Nothing is kept but the picture. */
export interface Try {
  readonly ask: 'try'
  readonly draft: Draft
  readonly frame: string
  /** Of the draft as it is, at this frame. */
  readonly facts: Sha
  readonly edits: readonly SheetEdit[]
}

/** Brings the fonts of a draft into the folder. No other question reaches the network. */
export interface FetchFonts { readonly ask: 'fonts'; readonly draft: Draft }

export interface DrawDraft {
  readonly ask: 'draw'
  readonly draft: Draft
  /** "390", "1440 dark", "1080x1350", or a medium by its name, such as "slide". */
  readonly frames: readonly string[]
  /** What was asked for. When non-empty on a non-specimen page, concrete URLs, emails, phone numbers and currency prices on the page are checked against it. */
  readonly brief: string
}

/** What came out otherwise in the second of two drawings, and what each change hangs on. */
export interface Differ {
  readonly ask: 'differ'
  /** The facts of the frames that both were drawn at, in the same order. */
  readonly before: readonly Sha[]
  readonly after: readonly Sha[]
  /** The marks of elements that are in both, as [before, after]. Left out when the sheet was typed anew. */
  readonly marks?: readonly (readonly [string, string])[]
}

/** What lies at a place of a drawing that somebody pointed at. */
export interface Place { readonly ask: 'place'; readonly facts: Sha; readonly x: number; readonly y: number }
/** An element of a drawing that somebody picked, by its mark. */
export interface Named { readonly ask: 'named'; readonly facts: Sha; readonly mark: string }
/** All that was measured in a drawing, once, so that whoever points at it is answered on the spot. */
export interface Measured { readonly ask: 'measured'; readonly facts: Sha }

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

/** A draft as files for whoever builds with it, in one tar. A foundation goes out without a page too, and with its specimen. */
export interface Carry {
  readonly ask: 'carry'
  readonly draft: Draft
  /** As `draw` answered it. */
  readonly page: Sha
  readonly pictures: readonly { readonly frame: string; readonly picture: Sha }[]
  /** "slow-bread" */
  readonly name: string
  /** "1.0.0". A draft that somebody takes without giving it out has none. */
  readonly version?: string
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

export type Question = Hello | ReadFoundation | ReadChanges | ReadFrames | ReadElement | EditSheet | Try | FetchFonts | DrawDraft | Differ | Place | Named | Measured | Look | Beside | Carry | Lift
export type Ask = Question['ask']

// -- Answers. --

export interface Shown {
  readonly frame: string
  /** In pixels of the page. */
  readonly width: number
  readonly height: number
  /** Of a narrow frame it has more pixels than the page, up to two for each. */
  readonly picture: Sha
  /** The picture cut into columns, at a size that a model reads. */
  readonly glance: Sha
  /** The drawing in words. */
  readonly outline: Sha
  /** What `differ` compares, and `place` and `named` look into. */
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
  /** The page alone, with its fonts and pictures inside. */
  readonly page: Sha
  readonly frames: readonly Shown[]
  /** The promises of the foundation in the order of their lines, then those that every design makes. Those about a page have no readings as long as there is none. */
  readonly bounds: readonly Bound[]
  /** What the draft refers to and is not there, a line each: a name without a value, a part, a picture. So is a promise that nothing can measure. */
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
  /** The closest measured box that the markup puts it into, by its place in the list. That one always stands before it. */
  readonly around?: number
  readonly x: number
  readonly y: number
  readonly width: number
  readonly height: number
  readonly fill?: string
  /** The name of the foundation that this colour has. */
  readonly ground?: string
  readonly font?: {
    readonly family: string
    readonly size: number
    readonly weight: number
    readonly style?: string
    readonly ink?: string
    /** The names of its size and of its colour. */
    readonly named?: { readonly size?: string; readonly ink?: string }
    readonly lead?: number
    readonly tracking?: number
    readonly align?: 'start' | 'center' | 'end' | 'justify'
  }
  /** How it takes its room. None for a drawing in which that was not measured. */
  readonly room?: {
    /** None for one that stands in a line of words, which gives it neither. */
    readonly width?: Taken
    readonly height?: Taken
    /** It lies out of the row, the column or the text that it is written in. */
    readonly free?: true
    /** What sets it beside others, where something does. */
    readonly among?: 'row' | 'column' | 'grid'
    /** None where it keeps nothing free. */
    readonly pads?: Sides
    /** In px. None for corners that are not round, and for those that are not round alike. */
    readonly radius?: number
    readonly opacity?: number
    /** How it sets what it holds, and how far apart. */
    readonly sets?: { readonly as: 'row' | 'column' | 'grid'; readonly gap: number }
  }
}

/** What an element was asked for along one side: a number of px, what it holds, all that there is, or a share of that. */
export type Taken = 'fixed' | 'hug' | 'fill' | 'share'

/** What a drawing has, and the names of its foundation that somebody can give to it, as they are there. */
export interface Measurements {
  readonly elements: readonly MeasuredElement[]
  readonly colours: readonly { readonly name: string; readonly is: string }[]
  /** Of letters, in px. */
  readonly sizes: readonly { readonly name: string; readonly px: number }[]
}

export interface Answers {
  readonly hello: { readonly engine: string } & (
    | { readonly browser: string; readonly none?: never }
    | { readonly browser?: never; readonly none: No }
  )
  readonly read: Foundation
  readonly changes: { readonly changes: readonly Change[] }
  /** Each as `Shown` names it. */
  readonly frames: { readonly frames: readonly string[] }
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
  /** The marks are those of the draft that was given, also where a change moved something. What a change adds has none of them, and is left out. */
  readonly try: Measurements & { readonly picture: Sha; readonly width: number; readonly height: number }
  readonly fonts: { readonly missing: readonly { readonly family: string; readonly why: string }[] }
  readonly draw: Drawn
  readonly differ: { readonly changes: readonly Changed[]; /** What is the same to the pixel, a line each. */ readonly same: readonly string[] }
  /** Nothing is there on an empty ground. */
  readonly place: { readonly mark?: string; readonly say: string }
  /** What to say of it, as `place` does, and where it lies, in CSS pixels of the page. */
  readonly named: { readonly say: string; readonly x: number; readonly y: number; readonly width: number; readonly height: number }
  /** In the order of the page: an element comes after what it lies in. */
  readonly measured: Measurements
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
