import { describe, expect, it } from 'vitest'
import { findSameValueColumns, type ComparableColumn } from './same-value-columns'

interface Row {
  readonly state: string
  readonly size: number
}

const COLUMNS: readonly ComparableColumn<Row>[] = [
  { id: 'state', key: (row) => row.state },
  { id: 'size', key: (row) => String(row.size) },
]

describe('findSameValueColumns', () => {
  it('finds the columns every row agrees on', () => {
    const rows = [{ state: 'running', size: 2 }, { state: 'running', size: 4 }, { state: 'running', size: 2 }]
    expect([...findSameValueColumns(rows, COLUMNS)]).toEqual(['state'])
  })

  it('finds every column when the rows are alike', () => {
    const rows = [{ state: 'off', size: 2 }, { state: 'off', size: 2 }]
    expect([...findSameValueColumns(rows, COLUMNS)].sort()).toEqual(['size', 'state'])
  })

  it('finds none when one row differs in each column', () => {
    const rows = [{ state: 'off', size: 2 }, { state: 'running', size: 2 }, { state: 'off', size: 8 }]
    expect(findSameValueColumns(rows, COLUMNS).size).toBe(0)
  })

  it('leaves the columns alone with fewer than two rows', () => {
    expect(findSameValueColumns([], COLUMNS).size).toBe(0)
    expect(findSameValueColumns([{ state: 'running', size: 2 }], COLUMNS).size).toBe(0)
  })
})
