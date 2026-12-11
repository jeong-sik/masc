import { describe, expect, it } from 'vitest'
import { decodeCableWakes } from './patchbay-cable-wakes'

describe('decodeCableWakes', () => {
  it('reads every wake status and keeps a wake whose Keeper the server could not name', () => {
    const statuses = ['SCHEDULED', 'DUE', 'RUNNING', 'SUCCEEDED', 'FAILED', 'CANCELLED', 'EXPIRED'] as const
    const read = decodeCableWakes({
      __typename: 'PatchbayCableWakes',
      total: 9,
      newest: statuses.map((status, i) => ({
        scheduleId: `s-${i}`,
        keeperName: i === 0 ? null : 'ada',
        requestedAt: 100 + i,
        dueAt: 200 + i,
        status,
      })),
    })
    expect(read.ok).toBe(true)
    if (!read.ok || read.value.kind !== 'wakes') return
    expect(read.value.total).toBe(9)
    expect(read.value.newest.map((w) => w.status)).toEqual([
      'scheduled', 'due', 'running', 'succeeded', 'failed', 'cancelled', 'expired',
    ])
    expect(read.value.newest[0]).toEqual({ scheduleId: 's-0', keeperName: null, requestedAt: 100, dueAt: 200, status: 'scheduled' })
  })

  it('says when the server could not read the ledger', () => {
    expect(decodeCableWakes({ __typename: 'PatchbayCableWakesUnreadable', detail: 'schedules.json: bad json' }))
      .toEqual({ ok: true, value: { kind: 'unreadable', detail: 'schedules.json: bad json' } })
  })

  it('refuses a status or a result it does not know', () => {
    const unknownStatus = decodeCableWakes({
      __typename: 'PatchbayCableWakes',
      total: 1,
      newest: [{ scheduleId: 's', keeperName: 'ada', requestedAt: 1, dueAt: 1, status: '%future added value' }],
    })
    expect(unknownStatus.ok).toBe(false)
    expect(decodeCableWakes({ __typename: '%other' }).ok).toBe(false)
  })
})
