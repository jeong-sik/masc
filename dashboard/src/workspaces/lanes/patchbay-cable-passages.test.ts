import { describe, expect, it } from 'vitest'
import type { PatchbayCablePassagesQuery$data } from '../../__generated__/PatchbayCablePassagesQuery.graphql'
import { decodeCablePassages } from './patchbay-cable-passages'
import { decodeUndeliveredReason } from '../../lib/patchbay-delivery'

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
  it('refuses a line not delivered that names no reason or an unknown one, and an unknown outcome', () => {
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: 'GATE_SHUT' })).ok).toBe(true)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: null })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: '%future added value' })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: '%future added value' })).ok).toBe(false)
  })
})
