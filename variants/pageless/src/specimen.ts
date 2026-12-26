// A foundation that has no page yet, drawn all the same: what it decides, in
// use, and in the amounts that it is meant for. The sheet comes from its lines
// alone, so that the same lines always give the same text.
import type { Decided } from './carry/decided.ts'
import type { Keep } from './foundation.ts'
import { type Facts, factsOf } from './specimen/facts.ts'
import { hearth } from './specimen/hearth.ts'
import { letter } from './specimen/letter.ts'
import type { Asked } from './specimen/set.ts'
import { strata } from './specimen/strata.ts'
import { worldsOf } from './specimen/worlds.ts'
import type { Values } from './values.ts'

/** How much there is of each colour, how they look where they touch, and what each of them is for. */
export const DESIGNS = ['strata', 'hearth', 'letter'] as const
export type Design = (typeof DESIGNS)[number]
export const isDesign = (word: string): word is Design => DESIGNS.some(d => d === word)
const DRAWN: Readonly<Record<Design, (facts: Facts, asked: Asked) => string>> = { strata, hearth, letter }

export const specimen = (decided: Decided, asked: Asked, design: Design = 'strata'): string => DRAWN[design](factsOf(decided), asked)

/** So many have room beside each other on a telephone. */
export const MOST_BESIDE = 3
/** Several of them on one sheet, with the same name in the same row. */
export const beside = (some: readonly Decided[], asked: Asked): string => worldsOf(some.map(factsOf), asked)

export interface Page {
  readonly html: string
  /** Nobody has written one yet, so this shows what is decided. */
  readonly specimen?: true
}
/**
 * The page of a draft, as long as there is none the specimen of its foundation.
 * Whoever draws a draft or looks at it asks here, so that all see the same. It
 * is made anew each time and kept nowhere, so it never says what no line says
 * any more.
 */
export const pageFor = (written: Page, foundation: Decided | undefined, lang: string): Page =>
  written.html.trim() || !foundation ? written : { html: specimen(foundation, { lang, words: [] }), specimen: true }

/** Whether a sheet of its colours can tell that this is kept. The others are about a page: how many sizes it has, how long its lines are, how much there is of a colour at least. */
export const isJudged = ({ measure, low }: Keep): boolean => measure === 'contrast' || (measure === 'area' && low === -Infinity)

/** Names that a specimen shows as a page would, as far as a line decides them. Which colour is the accent only a page tells. */
const SHOWN = ['paper', 'title.face']
/** Whether a habit is one of the foundation. The others are those of the specimen. */
export const isDecided = ({ by }: { readonly by?: string }, values: Values): boolean => SHOWN.some(name => name === by && values.has(name))
