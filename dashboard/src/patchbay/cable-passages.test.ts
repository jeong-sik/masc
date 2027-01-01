import { describe, expect, it } from 'vitest'
import type { PatchbayCablePassagesQuery$data } from '../__generated__/PatchbayCablePassagesQuery.graphql'
import { decodeCablePassages, retainEarlier, withEarlier, type CablePassagesOutcome } from './cable-passages'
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
      patchRevision: null,
      verificationId: null,
      turnHistory: null,
      ...line,
    }],
    waiting: null,
    unreadQueues: [],
  }
}

describe('returning to a recipient after reading older attempts', () => {
  const page = (name: string, start: number, before: string | null, changes: Partial<WireLine> = {}) => {
    const result = decodeCablePassages(linesWith({
      at: 1, keeperName: 'first', inQueue: false, turnHistory: {
        runningSince: null, runningRef: null, queueSample: null, before, overlaps: [],
        boundary: before ? 'WINDOW_LIMIT' : 'LOG_START',
        waitCoverage: before ? 'EARLIER_NEEDED' : 'REACHED_DELIVERY',
        attempts: [{ turnRef: name, openedAt: start, closedAt: start + 2, callsUntil: start + 3, outcome: 'COMPLETED' }],
      }, ...changes,
    }))
    if (!result.ok || result.value.kind !== 'lines') throw Error('Expected a readable cable')
    return { ...result.value, currentCursor: 'page' }
  }
  const expand = () => {
    const fresh = page('latest', 30, 'middle')
    const more = withEarlier(fresh, fresh.newest[0]!, page('middle', 20, 'first'))
    if (more.kind !== 'lines') throw Error('Expected two windows')
    return withEarlier(more, more.newest[0]!, page('first', 10, null))
  }
  const attempts = (result: CablePassagesOutcome) => result.kind === 'lines'
    ? result.newest[0]?.event?.history?.attempts.map(attempt => attempt.ref) : undefined

  it('reuses only the older windows and takes the new page and pin permission from the server', () => {
    const next = page('latest', 30, 'middle')
    const saved = expand()
    if (saved.kind !== 'lines') throw Error('Expected three windows')
    const joined = retainEarlier({ ...saved, pinnedKeeperReadable: true }, next)
    expect(attempts(joined)).toEqual(['first', 'middle', 'latest'])
    expect(joined.kind === 'lines' && joined.pinnedKeeperReadable).toBe(false)
    expect(attempts(retainEarlier(joined, next))).toEqual(['first', 'middle', 'latest'])
    const revoked = retainEarlier(joined, page('latest', 30, 'middle', { turnHistory: null }))
    expect(attempts(revoked)).toBeUndefined()
    expect(attempts(retainEarlier(revoked, next))).toEqual(['latest'])
    const blocked = { kind: 'unreadable' as const, detail: 'unavailable' }
    expect(retainEarlier(joined, blocked)).toBe(blocked)
  })

  it('drops earlier turns if a delivery, page, queue or log cursor changed, or a turn appears twice', () => {
    const saved = expand()
    const visible = page('latest', 30, 'middle')
    for (const replacement of [
      { ...visible, currentCursor: 'another-page' },
      page('latest', 30, 'changed'), page('latest', 30, null),
      page('latest', 30, 'middle', { eventRef: 'event-2' }),
      page('latest', 30, 'middle', { keeperName: 'second' }),
      page('latest', 30, 'middle', { inQueue: true }),
      page('latest', 30, 'middle', { at: 1_700_000_001 }),
      page('first', 30, 'middle'),
    ]) {
      expect(attempts(retainEarlier(saved, replacement))).toEqual(attempts(replacement))
    }
  })
})

describe('decodeUndeliveredReason', () => {
  it('refuses a reason the screen has no words for', () => {
    expect(decodeUndeliveredReason('%future added value').ok).toBe(false)
  })
})

describe('decodeCablePassages', () => {
  it('keeps the event identity separate from the subject and refuses an empty reference', () => {
    const patchRevision = 'b'.repeat(64)
    const decoded = decodeCablePassages(linesWith({ subjectKey: 'same-task', eventRef: 'event-b', patchRevision }))
    if (!decoded.ok || decoded.value.kind !== 'lines') throw new Error('Expected a delivery record')
    expect(decoded.value.newest[0]?.patchRevision).toBe(patchRevision)
    expect(decoded.value.newest[0]?.event).toEqual({ ref: 'event-b', verificationId: null, history: null })
    expect(decodeCablePassages(linesWith({ eventRef: ' ' })).ok).toBe(false)
  })

  it('keeps earlier failures when the exact submission is running again', () => {
    const turnHistory = {
      boundary: 'READ_ERROR', waitCoverage: 'NOT_MEASURED', before: null, overlaps: [],
      queueSample: null,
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
  it('requires a coherent queue sample before attributing tools to the selected event', () => {
    const current = { turnRef: 't3', startedAt: 30, wakeSource: 'QUEUED_INPUT', pendingTools: 2 } as const
    const base = { at: 10, keeperName: 'alpha', inQueue: true }
    const waiting = { runningSince: null, runningRef: null, boundary: 'LOG_START',
      waitCoverage: 'REACHED_DELIVERY', attempts: [], overlaps: [], before: null,
      queueSample: { observedAt: 33, current } } as const
    const receiving = { ...waiting, runningSince: current.startedAt, runningRef: current.turnRef }
    const decode = (turnHistory: NonNullable<WireLine['turnHistory']>, inQueue = true) =>
      decodeCablePassages(linesWith({ ...base, inQueue, turnHistory }))
    for (const [history, kind] of [[waiting, 'waiting'], [receiving, 'receiving']] as const) {
      const result = decode(history)
      if (!result.ok || result.value.kind !== 'lines') throw new Error('expected a queue sample')
      const sample = result.value.newest[0]?.event?.history?.sample
      expect(sample?.kind).toBe(kind)
      expect(sample?.kind === 'waiting' ? sample.other?.ref : sample?.pendingTools).toBe(kind === 'waiting' ? 't3' : 2)
      expect(decode(history, false).ok).toBe(false)
      expect(decode({ ...history, boundary: 'READ_ERROR' }).ok).toBe(false)
      expect(decode({ ...history, queueSample: { observedAt: Infinity, current } }).ok).toBe(false)
      for (const pendingTools of [-1, 1.5]) {
        expect(decode({ ...history, queueSample: { observedAt: 33, current: { ...current, pendingTools } } }).ok).toBe(false)
      }
    }
    expect(decode({ ...waiting, queueSample: { observedAt: 33, current: null } }).ok).toBe(true)
    expect(decode({ ...receiving, queueSample: { observedAt: 33, current: null } }).ok).toBe(false)
    expect(decode({ ...receiving, runningRef: 't4' }).ok).toBe(false)
    expect(decode({ ...receiving, runningSince: 31 }).ok).toBe(false)
    expect(decode({ ...receiving, queueSample: { observedAt: 33,
      current: { ...current, wakeSource: 'DIRECT_REQUEST' } } }).ok).toBe(false)
    expect(decode({ ...waiting, attempts: [{ turnRef: 't3', openedAt: 30, closedAt: 32, callsUntil: 33,
      outcome: 'COMPLETED' }] }).ok).toBe(false)
  })

  it('refuses a line not delivered that names no reason or an unknown one, and an unknown outcome', () => {
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: 'GATE_SHUT' })).ok).toBe(true)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: null })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: 'UNDELIVERED', undelivered: '%future added value' })).ok).toBe(false)
    expect(decodeCablePassages(linesWith({ outcome: '%future added value' })).ok).toBe(false)
  })
})
