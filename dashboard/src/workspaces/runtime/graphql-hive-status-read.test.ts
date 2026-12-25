import { graphqlOperation } from '../../test-support/graphql-request'
import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { runtimeAccountsForbiddenGqlBody } from '../../test-support/runtime-accounts-graphql'
import { GraphqlHivePanel, GraphqlHiveStatusCard, graphqlHivePublishLines } from './graphql-hive-status-card'
import {
  GRAPHQL_HIVE_STATUS_KEY,
  loadGraphqlHiveStatus,
  mapGraphqlHiveStatusData,
  type GraphqlHiveStatus,
} from './graphql-hive-status-read'

const OP = 'GraphqlHiveStatusReadQuery'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function isHiveStatusUrl(url: string): boolean {
  return graphqlOperation(url) === OP
}

const USAGE_OFF = { __typename: 'GraphqlHiveUsageOff', offReason: 'SETTINGS' } as const

function hiveBody(publish: Record<string, unknown>, usage: Record<string, unknown> = USAGE_OFF) {
  return {
    data: {
      graphqlHiveStatus: {
        settings: 'CONFIGURED',
        target: 'b7e1c3f0-0000-4000-8000-000000000001',
        settingsProblems: [],
        publish,
        deployment: null,
        usage,
      },
    },
  }
}

describe('graphql-hive-status-read (Query.graphqlHiveStatus via Relay)', () => {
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

  it('reads Query.graphqlHiveStatus via GET /graphql and maps a stopped publish', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const calls: Array<{ url: string; method: string; headers: Headers }> = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push({ url, method: init?.method ?? 'GET', headers: new Headers(init?.headers) })
      if (isHiveStatusUrl(url)) {
        return jsonResponse(hiveBody({
          __typename: 'GraphqlHivePublishStopped',
          at: 1_700_000_000,
          stopReason: 'REFUSED_STATUS',
          httpStatus: 401,
          detail: 'HTTP 401: Invalid token provided',
        }))
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const obs = await loadGraphqlHiveStatus('manual')
    expect(obs.kind).toBe('value')
    if (obs.kind !== 'value') return
    expect(obs.data).toEqual({
      settings: 'configured',
      target: 'b7e1c3f0-0000-4000-8000-000000000001',
      settingsProblems: [],
      publish: {
        kind: 'stopped',
        at: 1_700_000_000,
        reason: 'refused_status',
        httpStatus: 401,
        detail: 'HTTP 401: Invalid token provided',
      },
      deployment: null,
      usage: { kind: 'off', reason: 'settings' },
    })
    expect(calls).toHaveLength(1)
    expect(calls[0]?.method).toBe('GET')
    expect(calls[0]?.url).toContain(`operationName=${OP}`)
    // Tests build with no source identity: the name goes, the version does not.
    expect(calls[0]?.headers.get('x-graphql-client-name')).toBe('masc-dashboard')
    expect(calls[0]?.headers.has('x-graphql-client-version')).toBe(false)
  })

  it('triggers role re-check when Query.graphqlHiveStatus returns GraphQL FORBIDDEN', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin-1' })
    const seen: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seen.push(url)
      if (url.startsWith('/api/v1/auth/whoami')) {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-admin-1' }, role: 'worker' })
      }
      if (isHiveStatusUrl(url)) return jsonResponse(runtimeAccountsForbiddenGqlBody('Admin permission required'))
      return jsonResponse({}, 404)
    }) as typeof fetch

    const obs = await loadGraphqlHiveStatus('manual')
    expect(obs.kind).toBe('failed')
    if (obs.kind === 'failed') {
      expect(obs.error.kind).toBe('forbidden')
      expect(obs.error.message).toBe('Admin permission required')
    }
    await vi.waitFor(() => {
      expect(seen.some((u) => u.startsWith('/api/v1/auth/whoami'))).toBe(true)
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
    })
  })

  it('skips sending Query.graphqlHiveStatus when the caller is not Admin', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const fetchMock = vi.fn()
    globalThis.fetch = fetchMock as typeof fetch

    const obs = await loadGraphqlHiveStatus('manual')
    expect(obs.kind).toBe('absent')
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('fails closed on an unknown enum or union member', () => {
    const base = { settings: 'CONFIGURED', target: null, settingsProblems: [], deployment: null, usage: USAGE_OFF } as const
    const unknownMember = mapGraphqlHiveStatusData({ ...base, publish: { __typename: 'GraphqlHivePublishPaused' as '%other' } })
    expect(unknownMember.ok).toBe(false)
    if (!unknownMember.ok) expect(unknownMember.error.kind).toBe('decode')

    const unknownReason = mapGraphqlHiveStatusData({
      ...base,
      publish: {
        __typename: 'GraphqlHivePublishRetrying',
        at: 1,
        retryReason: 'QUEUE_FULL' as '%future added value',
        httpStatus: null,
        nextInSeconds: 60,
        detail: 'x',
      },
    })
    expect(unknownReason.ok).toBe(false)

    const unknownSettings = mapGraphqlHiveStatusData({
      settings: 'MIGRATING' as '%future added value',
      target: null,
      settingsProblems: [],
      publish: { __typename: 'GraphqlHivePublishOff', offReason: 'SETTINGS' },
      deployment: null,
      usage: USAGE_OFF,
    })
    expect(unknownSettings.ok).toBe(false)

    const ended = mapGraphqlHiveStatusData({
      ...base,
      publish: { __typename: 'GraphqlHivePublishEnded', at: 4, detail: 'Failure("publish")' },
    })
    expect(ended.ok && ended.value.publish).toEqual({ kind: 'ended', at: 4, detail: 'Failure("publish")' })
    expect(graphqlHivePublishLines({ kind: 'ended', at: 1_700_000_000, detail: 'x' })).toMatchObject({
      headline: '멈춤 · 오류로 끝남 · 재시작해야 다시 등록',
      failed: true,
    })

    // The usage decoder's own refusals are graphql-hive-usage-read.test.ts.
    const unknownUsage = mapGraphqlHiveStatusData({
      ...base,
      publish: { __typename: 'GraphqlHivePublishOff', offReason: 'SETTINGS' },
      usage: { __typename: 'GraphqlHiveUsagePaused' as '%other' },
    })
    expect(unknownUsage.ok).toBe(false)
    if (!unknownUsage.ok) expect(unknownUsage.error.kind).toBe('decode')
  })
})

describe('GraphqlHiveStatusCard', () => {
  const value = (data: GraphqlHiveStatus): Observed<GraphqlHiveStatus> =>
    ({ kind: 'value', data, stale: false, updatedAt: 0 })
  const cardText = (container: HTMLElement, testId: string) =>
    container.querySelector(`[data-testid="${testId}"]`)?.textContent?.replace(/\s+/g, ' ').trim() ?? null

  it('says the stop reason in words with its HTTP status and the server text', () => {
    const { container } = render(html`<${GraphqlHiveStatusCard} read=${value({
      settings: 'configured',
      target: 'target-1',
      settingsProblems: [],
      deployment: null,
      usage: { kind: 'off', reason: 'settings' },
      publish: { kind: 'stopped', at: 1_700_000_000, reason: 'refused_status', httpStatus: 401, detail: 'HTTP 401: Invalid token provided' },
    })} />`)
    const card = cardText(container, 'graphql-hive-status') ?? ''
    expect(card).toContain('설정됨')
    expect(card).toContain('target-1')
    expect(card).toContain('HTTP401')
    expect(cardText(container, 'graphql-hive-publish')).toBe('멈춤 · 요청 거절')
    expect(cardText(container, 'graphql-hive-detail')).toBe('HTTP 401: Invalid token provided')
  })

  it('says why the publish is off and lists the settings problems', () => {
    const { container } = render(html`<${GraphqlHiveStatusCard} read=${value({
      settings: 'refused',
      target: null,
      settingsProblems: ['graphql_hive.target: not a UUID'],
      deployment: null,
      usage: { kind: 'off', reason: 'settings' },
      publish: { kind: 'off', reason: 'settings' },
    })} />`)
    expect(cardText(container, 'graphql-hive-status')).toContain('설정 거절됨')
    expect(cardText(container, 'graphql-hive-settings-problem')).toBe('graphql_hive.target: not a UUID')
    expect(cardText(container, 'graphql-hive-publish')).toBe('꺼짐 · 설정에서 꺼짐')
    expect(container.querySelector('[data-testid="graphql-hive-detail"]')).toBeNull()
  })

  it('names a version Hive judged invalid and a retry with its wait', () => {
    const invalid = render(html`<${GraphqlHiveStatusCard} read=${value({
      settings: 'configured',
      target: 't',
      settingsProblems: [],
      deployment: null,
      usage: { kind: 'off', reason: 'settings' },
      publish: { kind: 'published', at: 1_700_000_000, initial: true, valid: false, link: null, pairWriteError: null },
    })} />`)
    expect(cardText(invalid.container, 'graphql-hive-publish')).toBe('등록됨 · Hive 가 유효하지 않다고 봤습니다')
    expect(cardText(invalid.container, 'graphql-hive-status')).toContain('첫 버전')

    const retry = render(html`<${GraphqlHiveStatusCard} read=${value({
      settings: 'configured',
      target: 't',
      settingsProblems: [],
      deployment: null,
      usage: { kind: 'off', reason: 'settings' },
      publish: { kind: 'retrying', at: 1_700_000_000, reason: 'server_error', httpStatus: 503, nextInSeconds: 60, detail: 'HTTP 503' },
    })} />`)
    expect(cardText(retry.container, 'graphql-hive-publish')).toBe('다시 시도 대기 · Hive 서버 오류')
    expect(cardText(retry.container, 'graphql-hive-status')).toContain('60초 뒤')
  })

  it('shows the upload of the Dashboard documents beside the publish', () => {
    const { container } = render(html`<${GraphqlHiveStatusCard} read=${value({
      settings: 'configured',
      target: 't',
      settingsProblems: [],
      publish: { kind: 'skipped', sdlSha256: 'sdl' },
      deployment: { kind: 'stopped', at: 1_700_000_000, reason: 'rejected', httpStatus: null, detail: 'Invalid input' },
      usage: { kind: 'off', reason: 'settings' },
    })} />`)
    expect(cardText(container, 'graphql-hive-publish')).toBe('이미 등록한 스키마라 건너뜀')
    expect(cardText(container, 'graphql-hive-deployment')).toBe('멈춤 · Hive 가 등록을 거절함')
    expect(cardText(container, 'graphql-hive-deployment-detail')).toBe('Invalid input')
  })

  it('shows the usage report: counts, the oldest unsent record and the stop with its answer', () => {
    const { container } = render(html`<${GraphqlHiveStatusCard} read=${value({
      settings: 'configured',
      target: 't',
      settingsProblems: [],
      deployment: null,
      publish: { kind: 'off', reason: 'settings' },
      usage: {
        kind: 'running',
        startedAt: 1_700_000_000,
        mode: 'stopped_until_restart',
        waitingReason: null,
        sent: 40,
        bufferFull: 2,
        hiveRejected: 1,
        resultUnknown: 3,
        buffered: 5,
        oldestUnsentAt: null,
        lastSuccessAt: 1_700_000_050,
        lastFailure: { at: 1_700_000_200, reason: 'count_mismatch', httpStatus: 200, detail: '200 counted 1 accepted and 0 rejected for 2 records' },
      },
    })} />`)
    expect(cardText(container, 'graphql-hive-usage')).toBe('멈춤 · 재시작해야 다시 보냄')
    const card = cardText(container, 'graphql-hive-status') ?? ''
    expect(card).toContain('보냄40')
    expect(card).toContain('버퍼 참2')
    expect(card).toContain('Hive 거절1')
    expect(card).toContain('결과 모름3')
    expect(card).toContain('가장 오래된 미전송없음')
    expect(cardText(container, 'graphql-hive-usage-failure')).toBe('마지막 실패 · 200 응답의 수가 묶음과 다름')
    expect(cardText(container, 'graphql-hive-usage-failure-detail')).toBe('200 counted 1 accepted and 0 rejected for 2 records')
  })

  it('draws nothing for a session that may not read it and an alert when the read failed', () => {
    const absent = render(html`<${GraphqlHiveStatusCard} read=${{ kind: 'absent' }} />`)
    expect(absent.container.querySelector('[data-testid="graphql-hive-status"]')).toBeNull()
    const failed = render(html`<${GraphqlHiveStatusCard} read=${{
      kind: 'failed',
      retryable: true,
      error: { kind: 'http', status: 503, code: 'unavailable', message: 'down', retryable: true },
    }} />`)
    expect(failed.container.querySelector('[role="alert"]')?.textContent).toContain('조회 실패: down')
  })
})

describe('GraphqlHivePanel', () => {
  const originalFetch = globalThis.fetch
  let reads = 0

  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    resourceCache.clearAll()
    reads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isHiveStatusUrl(String(input))) reads += 1
      return jsonResponse({ data: { graphqlHiveStatus: {
        settings: 'ABSENT', target: null, settingsProblems: [], deployment: null, usage: USAGE_OFF,
        publish: { __typename: 'GraphqlHivePublishOff', offReason: 'SETTINGS' },
      } } })
    }) as typeof fetch
  })

  afterEach(() => { globalThis.fetch = originalFetch })

  it('lists no step while the settings file has no Hive section', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const { container } = render(html`<${GraphqlHivePanel} />`)
    await vi.waitFor(() => { expect(container.querySelector('.hive-rest')).not.toBeNull(); expect(resourceCache.observe(GRAPHQL_HIVE_STATUS_KEY).value.kind).toBe('value') })
    expect(reads).toBe(1)
    expect(container.querySelectorAll('.hive-step')).toHaveLength(0)
  })

  it('asks for nothing and draws nothing for a member', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const { container } = render(html`<${GraphqlHivePanel} />`)
    await Promise.resolve()
    expect(reads).toBe(0)
    expect(container.querySelector('[data-testid="graphql-hive-status"]')).toBeNull()
  })
})
