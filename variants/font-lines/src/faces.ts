// The families that a page can have by their name alone, and how tall their
// letters are. scripts/fonts-table.ts writes the table of those that Google
// Fonts lists, and scripts/open-fonts-table.ts that of a few free ones that it
// does not list, or no longer.
import table from '../data/fonts.json' with { type: 'json' }
import openTable from '../data/open-fonts.json' with { type: 'json' }
import type { Level } from './level.ts'

export type Axis = 'opsz' | 'wdth' | 'wght'
export type Category = 'sans serif' | 'serif' | 'display' | 'handwriting' | 'monospace'
/** A file at an address that stays, and what it has to be. */
export interface Pinned { readonly from: string; readonly sha256: string }
/** Where a family comes from that Google Fonts does not list, and the texts that go wherever it goes. */
export interface Open { readonly files: readonly (Pinned & { readonly weight: string; readonly italic?: true })[]; readonly licence: readonly Pinned[] }
export interface Family {
  readonly family: string
  /** Other names that pages have for it, such as that of the file that varies. */
  readonly also?: readonly string[]
  readonly category: Category
  readonly korean: boolean
  readonly italic: boolean
  /** Those that stand upright. A family that only leans has none. */
  readonly weights: readonly number[]
  readonly axes: Partial<Record<Axis, readonly [number, number]>>
  readonly level: Level | undefined
  readonly open?: Open
}

/** What pages call a family, its own name first. */
export const namesOf = ({ family, also = [] }: Family): readonly string[] => [family, ...also]

type Row = readonly [family: string, category: Category, korean: number, italic: number, weights: readonly number[], axes: Family['axes'], level: readonly [number, number, number] | null]
const served = (table as unknown as readonly Row[]).map(([family, category, korean, italic, weights, axes, level]): Family =>
  ({ family, category, korean: !!korean, italic: !!italic, weights, axes, level: level ? { hangul: level[0], capital: level[1], middle: level[2] } : undefined }))
/** By every name that a family has, in lower case. */
export const families: ReadonlyMap<string, Family> = new Map([...served, ...(openTable as unknown as readonly Family[])]
  .flatMap(family => namesOf(family).map(name => [name.toLowerCase(), family] as const)))
