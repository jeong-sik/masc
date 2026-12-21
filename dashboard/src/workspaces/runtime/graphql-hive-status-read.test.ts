import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { runtimeAccountsForbiddenGqlBody } from '../../test-support/runtime-accounts-graphql'
import { GraphqlHiveStatusCard } from './graphql-hive-status-card'
import {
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
  return url.includes('/graphql') && url.includes(OP)
}

function hiveBody(publish: Record<string, unknown>) {
  return {
    data: {
      graphqlHiveStatus: {
        settings: 'CONFIGURED',
        target: 'b7e1c3f0-0000-4000-8000-000000000001',
        settingsProblems: [],
        publish,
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
    const calls: Array<{ url: string; method: string }> = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push({ url, method: init?.method ?? 'GET' })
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
    })
    expect(calls).toHaveLength(1)
    expect(calls[0]?.method).toBe('GET')
    expect(calls[0]?.url).toContain(`operationName=${OP}`)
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
    const base = { settings: 'CONFIGURED', target: null, settingsProblems: [] } as const
    const unknownMember = mapGraphqlHiveStatusData({ ...base, publish: { __typename: '%other' } })
    expect(unknownMember.ok).toBe(false)
    if (!unknownMember.ok) expect(unknownMember.error.kind).toBe('decode')

    const unknownReason = mapGraphqlHiveStatusData({
      ...base,
      publish: {
        __typename: 'GraphqlHivePublishRetrying',
        at: 1,
        retryReason: '%future added value',
        httpStatus: null,
        nextInSeconds: 60,
        detail: 'x',
      },
    })
    expect(unknownReason.ok).toBe(false)

    const unknownSettings = mapGraphqlHiveStatusData({
      settings: '%future added value',
      target: null,
      settingsProblems: [],
      publish: { __typename: 'GraphqlHivePublishOff', offReason: 'SETTINGS' },
    })
    expect(unknownSettings.ok).toBe(false)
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
      publish: { kind: 'published', at: 1_700_000_000, initial: true, valid: false, link: null, pairWriteError: null },
    })} />`)
    expect(cardText(invalid.container, 'graphql-hive-publish')).toBe('등록됨 · Hive 가 유효하지 않다고 봤습니다')
    expect(cardText(invalid.container, 'graphql-hive-status')).toContain('첫 버전')

    const retry = render(html`<${GraphqlHiveStatusCard} read=${value({
      settings: 'configured',
      target: 't',
      settingsProblems: [],
      publish: { kind: 'retrying', at: 1_700_000_000, reason: 'server_error', httpStatus: 503, nextInSeconds: 60, detail: 'HTTP 503' },
    })} />`)
    expect(cardText(retry.container, 'graphql-hive-publish')).toBe('다시 시도 대기 · Hive 서버 오류')
    expect(cardText(retry.container, 'graphql-hive-status')).toContain('60초 뒤')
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
