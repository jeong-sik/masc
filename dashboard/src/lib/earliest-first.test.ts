import { describe, expect, it } from 'vitest'
import { earliestFirst } from './earliest-first'

interface Row {
  readonly key: string
  readonly since: number | null
}

const keys = (rows: readonly Row[]): string[] => rows.map((row) => row.key)
const sinceOf = (row: Row): number | null => row.since

describe('lib/earliest-first', () => {
  it('puts the earliest instant first', () => {
    const rows: Row[] = [{ key: 'late', since: 300 }, { key: 'early', since: 100 }, { key: 'mid', since: 200 }]
    expect(keys(earliestFirst(rows, sinceOf))).toEqual(['early', 'mid', 'late'])
  })

  it('keeps items with no instant after the timed ones, in the place they had', () => {
    const rows: Row[] = [{ key: 'none-a', since: null }, { key: 'timed', since: 100 }, { key: 'none-b', since: null }]
    expect(keys(earliestFirst(rows, sinceOf))).toEqual(['timed', 'none-a', 'none-b'])
  })

  it('keeps the order of items with the same instant', () => {
    const rows: Row[] = [{ key: 'first', since: 100 }, { key: 'second', since: 100 }]
    expect(keys(earliestFirst(rows, sinceOf))).toEqual(['first', 'second'])
  })

  it('does not change the list it was given', () => {
    const rows: Row[] = [{ key: 'late', since: 300 }, { key: 'early', since: 100 }]
    earliestFirst(rows, sinceOf)
    expect(keys(rows)).toEqual(['late', 'early'])
  })
})
