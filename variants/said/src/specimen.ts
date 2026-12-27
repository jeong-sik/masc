// A foundation that has no page yet, drawn all the same: what it decides, in
// use, and in the amounts that it is meant for. The sheet comes from its lines
// alone, so that the same lines always give the same text.
import type { Decided } from './carry/decided.ts'
import type { Keep } from './foundation.ts'
import { factsOf } from './specimen/facts.ts'
import { strata } from './specimen/strata.ts'
import { isBlank } from './tree.ts'
import type { Values } from './values.ts'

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
  !isBlank(written.html) || !foundation ? written : { html: strata(factsOf(foundation), lang), specimen: true }

/** Whether a sheet of its colours can tell that this is kept. The others are about a page: how many sizes it has, how long its lines are, how much there is of a colour at least. */
export const isJudged = ({ measure, low }: Keep): boolean => measure === 'contrast' || (measure === 'area' && low === -Infinity)

/** Names that a specimen shows as a page would, as far as a line decides them. Which colour is the accent only a page tells. */
const SHOWN = ['paper', 'title.face']
/** Whether a habit is one of the foundation. The others are those of the specimen. */
export const isDecided = ({ by }: { readonly by?: string }, values: Values): boolean => SHOWN.some(name => name === by && values.has(name))
