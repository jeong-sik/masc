// A foundation that has no page yet, drawn all the same: what it decides, in
// use, and in the amounts that it is meant for. The sheet comes from its lines
// alone, so that the same lines always give the same text.
import type { Decided } from './carry/decided.ts'
import type { Foundation, Keep } from './foundation.ts'
import { type Facts, factsOf } from './specimen/facts.ts'
import { hearth } from './specimen/hearth.ts'
import { letter } from './specimen/letter.ts'
import type { Asked } from './specimen/set.ts'
import { strata } from './specimen/strata.ts'
import { worldsOf } from './specimen/worlds.ts'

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

/** Whether a sheet of its colours can tell that this is kept. The others are about a page: how many sizes it has, how long its lines are, how much there is of a colour at least. */
export const isJudged = ({ measure, low }: Keep): boolean => measure === 'contrast' || (measure === 'area' && low === -Infinity)
/** What a specimen is drawn with. */
export const judged = (read: Foundation): Foundation => ({ ...read, promises: read.promises.filter(isJudged) })
