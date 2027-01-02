import { describe, expect, it } from 'vitest'
import { decisionGaps, type DecisionPages } from './connector-decision-model'
import { decodeReceiptCounts, gapsFor, withoutRead } from './connector-timeline-unread'
import type { Receipt } from './external-activity'

const message = (ts: number, id: string, keeper = 'studio'): Receipt => ({
  id, ts, keeper, service: 'slack', kind: 'message', state: 'received', label: null, tenantId: null, http: null,
})
const row = { at: 600, keeper: 'studio', service: 'slack', kind: 'message', state: 'received', count: 4 }
const answer = (counts: unknown[], from = 300) => ({ schema: 'masc.external_activity.counts.v1', step: 300, from, counts })
const period = { from: 300, until: 1200 }

describe('Receipts the server only counted', () => {
  it('reads the counts of the period it asked for and nothing else', () => {
    expect(decodeReceiptCounts(answer([row]), period)).toMatchObject([{ ...row, outcome: 'succeeded', connection: { providerId: 'slack' } }])
    for (const broken of [
      answer([row], 0), { ...answer([row]), step: 60 }, answer([{ ...row, at: 1200 }]), answer([{ ...row, at: 0 }]), answer([{ ...row, at: 601 }]),
      answer([{ ...row, count: 0 }]), answer([{ ...row, service: 'fax' }]), answer([{ ...row, kind: 'toString' }]), answer([{ ...row, state: 'lost' }]),
    ]) expect(() => decodeReceiptCounts(broken, period)).toThrow()
  })

  it('takes out the receipts already on the list, and only those behind the page the count began at', () => {
    const counts = decodeReceiptCounts(answer([row, { ...row, keeper: 'art', count: 1 }]), period)
    const tail = message(700, 'm')
    // One stands before the page's end, one ties with it and comes after, one belongs to another five minutes.
    const read = [message(710, 'z'), tail, message(700, 'a'), message(650, 'b'), message(500, 'c'), message(640, 'd', 'art')]
    expect(withoutRead(counts, tail, read)).toMatchObject([{ keeper: 'studio', count: 2 }])
  })
})

describe('What the lists of decisions leave out', () => {
  const pages: DecisionPages = {
    inputs: { rows: [] }, asks: { rows: [] }, approvals: { rows: [] }, gate: { rows: [] }, history: { rows: [] },
  }

  const connected = new Set(['github'])
  const gapsIn = (changes: Partial<DecisionPages>) => decisionGaps({ ...pages, ...changes }, connected)

  it('names no gap when every list is whole', () => {
    expect(gapsIn({})).toEqual([])
    expect(gapsIn({ asks: { rows: [], reached: 500, earlierByKeeper: new Map() } })).toEqual([])
  })

  it('names the Keepers whose older questions were counted, and the moment an unfinished history reached', () => {
    const gaps = gapsIn({ asks: { rows: [], reached: 500, earlierByKeeper: new Map([['studio', 2], ['art', 0]]) },
      history: { rows: [], reached: 700, next: 'f'.repeat(64) } })
    expect(gaps).toMatchObject([{ until: 500, keeper: 'studio' }, { until: 700 }])
    expect(gaps[1]!.services).toBeUndefined()
  })

  it('expects more behind a Gate list that was cut short, even one that holds no decision', () => {
    const gate = { scope: 'all', windowMinutes: 1440, returned: 0 } as const
    expect(gapsIn({ gate: { rows: [], reached: 600, gateHistory: { ...gate, partial: false } } })).toEqual([])
    expect(gapsIn({ gate: { rows: [], reached: Infinity, gateHistory: { ...gate, partial: true } } })).toMatchObject([{ until: Infinity }])
  })

  it('takes an unread list for one that can have left anything out', () => {
    const gaps = gapsIn({ gate: null, approvals: { rows: [], issue: 'x' } })
    expect(gaps.map(gap => gap.until)).toEqual([Infinity, Infinity])
    // A decision about a connected service stands in that service's column.
    for (const gap of gaps) expect(gap.services?.has('github')).toBe(true)
    expect(gapsFor(gaps, { services: ['github'] })).toHaveLength(2)
    expect(gapsFor(gaps, { services: ['slack'] })).toHaveLength(0)
  })
})
