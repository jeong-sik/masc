import { describe, expect, it } from 'vitest'
import type { PatchbayCablePassagesQuery$data } from '../__generated__/PatchbayCablePassagesQuery.graphql'
import { decodeCablePassages } from './cable-passages'
import { decodeUndeliveredReason } from '../lib/patchbay-delivery'

type Payload = PatchbayCablePassagesQuery$data['patchbayCablePassages']
type WireLine = Extract<Payload, { readonly __typename: 'PatchbayCablePassageLines' }>['newest'][number]

function linesWith(line: Partial<WireLine>): Payload {
  return {
    __typename: 'PatchbayCablePassageLines',
    total: 1, currentCursor: null, nextCursor: null, pinnedKeeperReadable: false,
    newest: [{
      at: 1_700_000_000,
      subjectKey: 'task-1',
      channelId: null,
      keeperName: null,
      outcome: 'DELIVERED',
      undelivered: null,
      refusalDetail: null,
      inQueue: null,
      eventRef: 'event-1',
      verificationId: null,
      turnHistory: null,
      ...line,
    }],
    waiting: null,
    unreadQueues: [],
  }
}

describe('decodeUndeliveredReason', () => {
  it('refuses a reason the screen has no words for', () => {
    expect(decodeUndeliveredReason('%future added value').ok).toBe(false)
  })
})

describe('decodeCablePassages', () => {
  it('keeps the event identity separate from the subject and refuses an empty reference', () => {
    const decoded = decodeCablePassages(linesWith({ subjectKey: 'same-task', eventRef: 'event-b' }))
    if (!decoded.ok || decoded.value.kind !== 'lines') throw new Error('Expected a delivery record')
    expect(decoded.value.newest[0]?.event).toEqual({ ref: 'event-b', verificationId: null, history: null })
    expect(decodeCablePassages(linesWith({ eventRef: ' ' })).ok).toBe(false)
  })

  it('keeps earlier failures when the exact submission is running again', () => {
    const turnHistory = {
      boundary: 'READ_ERROR', waitCoverage: 'NOT_MEASURED', before: null, overlaps: [],
      runningSince: 30,
      runningRef: 't3',
      attempts: [
        { turnRef: 't1', openedAt: 10, closedAt: 11, callsUntil: 12, outcome: 'ERRORED' },
        { turnRef: 't2', openedAt: 20, closedAt: 19, callsUntil: 21, outcome: 'CANCELLED' },
      ],
    } as const
    const line = { keeperName: 'alpha', verificationId: 'vrf-one', inQueue: true, turnHistory }
    const result = decodeCablePassages(linesWith(line))
    if (!result.ok || result.value.kind !== 'lines') throw new Error('expected cable records')
    const event = result.value.newest[0]?.event
    expect(event?.verificationId).toBe('vrf-one')
    expect(event?.history).toMatchObject({
      keeper: 'alpha', running: { ref: 't3', start: 30 }, boundary: 'READ_ERROR', waitCoverage: 'NOT_MEASURED',
      attempts: [{ ref: 't1', outcome: 'ERRORED' }, { ref: 't2', outcome: 'CANCELLED' }],
    })
    expect(decodeCablePassages(linesWith({ ...line, inQueue: false })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ ...line, turnHistory: { ...turnHistory, runningRef: null } })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ ...line, turnHistory: { ...turnHistory, runningRef: 't1' } })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ ...line, outcome: 'ALREADY_HELD' })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ ...line, keeperName: null })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ ...line, turnHistory: {
      ...turnHistory, waitCoverage: '%future added value',
    } })).ok).toBe(false)
    const outsideClock = { ...turnHistory, runningSince: Number.MAX_VALUE }
    expect(decodeCablePassages(linesWith({ ...line, turnHistory: outsideClock })).ok).toBe(false)
    const invalid = { ...turnHistory.attempts[0], callsUntil: 11 }
    expect(decodeCablePassages(linesWith({ ...line, turnHistory: { ...turnHistory, attempts: [invalid] } })).ok).toBe(false)
  })
  it('refuses a line not delivered that names no reason or an unknown one, and an unknown outcome', () => {
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: 'GATE_SHUT' })).ok).toBe(true)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: null })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: '%future added value' })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: '%future added value' })).ok).toBe(false)
  })
})
