/** What stands where in the row of a Keeper: the face, the name, the wax and the number. */

import type { SceneKeeper } from '../scene'
import { waxRule, type WaxRule } from './scales'
import type { Row } from './seats'

/** Rows in two columns that are not large have little room for wax. */
const isNarrow = (row: Row, alone: boolean) => !row.large && !alone
const NARROW_WAX = 0.185
/** What the longest wax leaves of a small row for the face and the name. */
const MOST_OF_NARROW = 0.36
const wideWax = (width: number) => Math.min(176, width * 0.31)

/** Whether the rows stand in one column. */
export const standAlone = (rows: readonly Row[]): boolean => !rows.some((r) => r.second)

/** One rule for all rows, so that more work is never shorter than less. */
export function waxOf(rows: readonly Row[], keepers: ReadonlyMap<string, SceneKeeper>): WaxRule {
  const most = Math.max(0, ...rows.map((r) => (r.keeper === null ? null : keepers.get(r.keeper)?.backlog) ?? 0))
  const across = Math.max(0, ...rows.map((r) => r.x + r.w)) - Math.min(...rows.map((r) => r.x)), second = rows.find((r) => r.second)
  return waxRule(most, wideWax(Math.max(0, across)), second === undefined ? null : second.w * NARROW_WAX)
}

const NARROW_NUMBER = 36

export interface RowParts {
  readonly who: { readonly x: number; readonly w: number }
  /** It hangs beside the number, and the name has all that is left. */
  readonly wax: { readonly x: number; readonly y: number; readonly length: number }
  /** Width of the number at the right end. */
  readonly number: number
}

export function rowParts(row: Row, alone: boolean, backlog: number | null, rule: WaxRule): RowParts {
  const narrow = isNarrow(row, alone), number = row.large ? 104 : narrow ? NARROW_NUMBER : 56, right = row.x + row.w - number - (narrow ? 4 : 10)
  const length = backlog === null || backlog === 0 ? 0 : Math.min(rule.length(backlog), narrow ? row.w * MOST_OF_NARROW : Infinity)
  const x = right - length, whoX = row.x + row.face + (row.large ? 14 : 10)
  return { number, wax: { x, y: row.cy - (row.large ? 27 : 9), length }, who: { x: whoX, w: x - whoX - (narrow ? 8 : 12) } }
}
