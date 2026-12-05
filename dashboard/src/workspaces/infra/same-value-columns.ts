/**
 * Infra tables: a column that says the same thing in every row tells no row
 * from another. The table leaves it out and says it once above itself
 * (RFC runtime-and-infra-screens D5, rule 3).
 */

/** A column whose cells can be compared across rows. */
export interface ComparableColumn<R> {
  readonly id: string
  /** Rows with equal keys draw the same cell: the same words in the same tone. */
  readonly key: (row: R) => string
}

/** Below two rows there is nothing to compare, and a column is left alone. */
const MIN_ROWS_TO_COMPARE = 2

/** The ids of the columns whose cell is the same in every row. */
export function findSameValueColumns<R>(
  rows: readonly R[],
  columns: readonly ComparableColumn<R>[],
): ReadonlySet<string> {
  const [first] = rows
  if (first === undefined || rows.length < MIN_ROWS_TO_COMPARE) return new Set()
  const same = new Set<string>()
  for (const column of columns) {
    const key = column.key(first)
    if (rows.every((row) => column.key(row) === key)) same.add(column.id)
  }
  return same
}
