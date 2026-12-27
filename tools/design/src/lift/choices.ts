// What the author of a page chose: every value that its sheet writes out or
// keeps in a custom property, what it comes to on each screen, and the elements
// and words that wear it.
import type { Gone } from './course.ts'
import type { Sort } from './decides.ts'
import { keptIn, type Known } from './kept.ts'
import type { Place, Statement } from './places.ts'
import type { Readings } from './readings.ts'
import { wearing, type Worn } from './wearing.ts'
import { writtenOut } from './written.ts'

export interface Choice extends Gone {
  readonly sort: Sort
  /** The custom property that keeps it, or none where it is written out. */
  readonly own: string | undefined
  /** The declarations that gave it to the page in the light and in the dark, where the same did so on both screens. */
  readonly by: readonly Statement[]
  readonly places: readonly Place[]
  readonly worn: readonly Worn[]
  /** A custom property that no rule uses. */
  readonly idle: boolean
}
/** What stays in the sheet as it is, and why. */
export interface Stays { readonly what: string; readonly sort: Sort | undefined; readonly why: string }
export interface Chosen { readonly made: readonly Choice[]; readonly stay: readonly Stays[] }

export function choices(said: readonly Statement[], readings: Readings, known: Known): Chosen {
  const stay: Stays[] = [], worn = wearing(said, readings)
  const written = [...writtenOut(said, readings, stay)].map(([place, gone]): Choice => ({ ...gone, sort: place.sort, own: undefined, by: [], places: [place], worn: worn.get(place) ?? [], idle: false }))
  return { made: [...written, ...keptIn(said, readings, worn, known, stay)], stay }
}
