// The families that Google Fonts serves, and how tall their letters are. The
// table is written by scripts/fonts-table.ts.
import table from '../data/fonts.json' with { type: 'json' }
import type { Level } from './level.ts'

export type Axis = 'opsz' | 'wdth' | 'wght'
export type Category = 'sans serif' | 'serif' | 'display' | 'handwriting' | 'monospace'
export interface Family {
  readonly family: string
  readonly category: Category
  readonly korean: boolean
  readonly italic: boolean
  /** Those that stand upright. A family that only leans has none. */
  readonly weights: readonly number[]
  readonly axes: Partial<Record<Axis, readonly [number, number]>>
  readonly level: Level | undefined
}

type Row = readonly [family: string, category: Category, korean: number, italic: number, weights: readonly number[], axes: Family['axes'], level: readonly [number, number, number] | null]
export const families: ReadonlyMap<string, Family> = new Map((table as unknown as readonly Row[]).map(([family, category, korean, italic, weights, axes, level]) =>
  [family.toLowerCase(), { family, category, korean: !!korean, italic: !!italic, weights, axes, level: level ? { hangul: level[0], capital: level[1], middle: level[2] } : undefined }]))

