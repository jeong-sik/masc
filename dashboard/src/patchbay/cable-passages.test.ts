import { describe, expect, it } from 'vitest'
import type { PatchbayCablePassagesQuery$data } from '../__generated__/PatchbayCablePassagesQuery.graphql'
import { decodeCablePassages } from './cable-passages'
import { decodeUndeliveredReason } from '../lib/patchbay-delivery'

type Payload = PatchbayCablePassagesQuery$data['patchbayCablePassages']
type WireLine = Extract<Payload, { readonly __typename: 'PatchbayCablePassageLines' }>['newest'][number]

function linesWith(line: Partial<WireLine>): Payload {
  return {
    __typename: 'PatchbayCablePassageLines',
    total: 1,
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
      turnOpenedAt: null,
      turnClosedAt: null,
      turnCallsUntil: null,
      turnRef: null,
      turnOutcome: null,
      turnLogUnreadable: false,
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
    expect(decoded.value.newest[0]?.event).toEqual({ ref: 'event-b', turn: { kind: 'unobserved' } })
    expect(decodeCablePassages(linesWith({ eventRef: ' ' })).ok).toBe(false)
  })

  it('keeps an unreadable log, a running turn and a failed turn distinct from delivery', () => {
    const take = (fields: Partial<WireLine>) => {
      const result = decodeCablePassages(linesWith({ keeperName: 'alpha', ...fields }))
      if (!result.ok || result.value.kind !== 'lines') throw new Error('expected cable records')
      return result.value.newest[0]?.event?.turn
    }
    expect(take({ inQueue: false })).toEqual({ kind: 'unobserved' })
    expect(take({ turnLogUnreadable: true })).toEqual({ kind: 'unreadable' })
    expect(take({ inQueue: true, turnOpenedAt: 10 })).toEqual({ kind: 'running', at: 10 })
    expect(take({ turnOpenedAt: 10, turnClosedAt: 11, turnCallsUntil: 12, turnOutcome: 'ERRORED', turnRef: 't' }))
      .toMatchObject({ kind: 'finished', outcome: 'ERRORED', ref: 't' })
    expect(decodeCablePassages(linesWith({ turnOutcome: 'COMPLETED' })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ keeperName: 'alpha', turnRef: 't', turnOpenedAt: 10 })).ok).toBe(false)
  })
  it('refuses a line not delivered that names no reason or an unknown one, and an unknown outcome', () => {
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: 'GATE_SHUT' })).ok).toBe(true)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: null })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: '%future added value' })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: '%future added value' })).ok).toBe(false)
  })
})
