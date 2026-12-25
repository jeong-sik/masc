import { graphqlOperation } from '../../test-support/graphql-request'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { loadGraphqlHiveStatus } from './graphql-hive-status-read'
import { graphqlHiveUsageLines } from './graphql-hive-usage-lines'
import { mapGraphqlHiveUsage, type GraphqlHiveUsage } from './graphql-hive-usage-read'

const RUNNING = {
  __typename: 'GraphqlHiveUsageRunning',
  startedAt: 1_700_000_000,
  mode: 'STOPPED_UNTIL_NEW_RECORD',
  waitingReason: null,
  sent: 40,
  bufferFull: 2,
  hiveRejected: 1,
  resultUnknown: 0,
  buffered: 5,
  oldestUnsentAt: 1_700_000_100,
  lastSuccessAt: null,
  lastFailure: { at: 1_700_000_200, failureReason: 'REFUSED_STATUS', httpStatus: 401, detail: 'HTTP 401: bad version' },
} as const

const MAPPED: GraphqlHiveUsage = {
  kind: 'running',
  startedAt: 1_700_000_000,
  mode: 'stopped_until_new_record',
  waitingReason: null,
  sent: 40,
  bufferFull: 2,
  hiveRejected: 1,
  resultUnknown: 0,
  buffered: 5,
  oldestUnsentAt: 1_700_000_100,
  lastSuccessAt: null,
  lastFailure: { at: 1_700_000_200, reason: 'refused_status', httpStatus: 401, detail: 'HTTP 401: bad version' },
}

describe('graphql-hive-usage-read', () => {
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
  })

  afterEach(() => {
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('reads the usage report through Query.graphqlHiveStatus with its counts, times and last failure', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) !== 'GraphqlHiveStatusReadQuery') return new Response('{}', { status: 404 })
      return new Response(JSON.stringify({ data: { graphqlHiveStatus: {
        settings: 'CONFIGURED',
        target: null,
        settingsProblems: [],
        publish: { __typename: 'GraphqlHivePublishOff', offReason: 'SETTINGS' },
        usage: RUNNING,
      } } }), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }) as typeof fetch

    const obs = await loadGraphqlHiveStatus('manual')
    expect(obs.kind).toBe('value')
    if (obs.kind === 'value') expect(obs.data.usage).toEqual(MAPPED)
  })

  it('maps every member and fails closed on a value this build does not know', () => {
    expect(mapGraphqlHiveUsage(RUNNING)).toEqual({ ok: true, value: MAPPED })
    expect(mapGraphqlHiveUsage({ __typename: 'GraphqlHiveUsageOff', offReason: 'NOT_STARTED' }))
      .toEqual({ ok: true, value: { kind: 'off', reason: 'not_started' } })
    expect(mapGraphqlHiveUsage({ __typename: 'GraphqlHiveUsageTokenUnread', detail: 'locked' }))
      .toEqual({ ok: true, value: { kind: 'token_unread', detail: 'locked' } })
    expect(mapGraphqlHiveUsage({ __typename: 'GraphqlHiveUsageEnded', at: 5, detail: 'Failure("usage")' }))
      .toEqual({ ok: true, value: { kind: 'ended', at: 5, detail: 'Failure("usage")' } })

    const unknown = [
      { __typename: 'GraphqlHiveUsagePaused' as '%other' },
      { __typename: 'GraphqlHiveUsageOff', offReason: 'QUEUE_FULL' as '%future added value' },
      { ...RUNNING, mode: 'PAUSED' as '%future added value' },
      { ...RUNNING, lastFailure: { ...RUNNING.lastFailure, failureReason: 'QUEUE_FULL' as '%future added value' } },
    ] as const
    for (const raw of unknown) expect(mapGraphqlHiveUsage(raw).ok).toBe(false)
  })
})

describe('graphqlHiveUsageLines', () => {
  it('says why reporting is off, and marks only a start that could not read the token as failed', () => {
    expect(graphqlHiveUsageLines({ kind: 'off', reason: 'settings' }))
      .toMatchObject({ headline: '꺼짐 · 설정에서 꺼짐', failed: false, detail: null, lastFailure: null })
    expect(graphqlHiveUsageLines({ kind: 'token_unread', detail: 'hive_usage is not configured in the store' }))
      .toMatchObject({
        headline: '꺼짐 · 시작할 때 hive_usage 기록을 읽지 못함',
        failed: true,
        detail: 'hive_usage is not configured in the store',
      })
  })

  it('says the sending fiber ended, when, and with what', () => {
    expect(graphqlHiveUsageLines({ kind: 'ended', at: 1_700_000_000, detail: 'Failure("usage")' })).toEqual({
      headline: '멈춤 · 오류로 끝남 · 재시작해야 다시 보냄',
      failed: true,
      facts: [{ label: '시각', value: '11-14 22:13:20' }],
      detail: 'Failure("usage")',
      lastFailure: null,
    })
  })

  it('shows what a waiting buffer waits for and counts a stop as failed', () => {
    const waiting = graphqlHiveUsageLines({
      ...MAPPED,
      mode: 'waiting_for_token',
      waitingReason: 'hive_usage does not read: locked',
      lastFailure: null,
    })
    expect(waiting).toMatchObject({
      headline: 'hive_usage 기록을 기다리는 중',
      failed: false,
      detail: 'hive_usage does not read: locked',
      lastFailure: null,
    })

    const stopped = graphqlHiveUsageLines(MAPPED)
    expect(stopped.failed).toBe(true)
    expect(stopped.facts).toContainEqual({ label: '가장 오래된 미전송', value: '11-14 22:15:00' })
    expect(stopped.facts).toContainEqual({ label: '마지막 성공', value: '없음' })
    expect(stopped.lastFailure).toEqual({
      headline: '마지막 실패 · 요청 거절',
      facts: [{ label: 'HTTP', value: '401' }, { label: '시각', value: '11-14 22:16:40' }],
      detail: 'HTTP 401: bad version',
    })
  })
})
