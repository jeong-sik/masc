import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  isRuntimeAccountsGqlUrl,
  runtimeAccountsForbiddenGqlBody,
  runtimeAccountsGqlBody,
} from '../../test-support/runtime-accounts-graphql'
import {
  loadRuntimeAccounts,
  mapRuntimeAccountsData,
} from './operator-accounts-read'
import type { ProviderUsageScope } from './types'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

describe('operator-accounts-read (Query.runtimeAccounts via Relay)', () => {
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

  it('fetches Query.runtimeAccounts via GET /graphql and maps all credential, window, utilization, and standing variants', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fixtures: readonly ProviderUsageScope[] = [
      {
        scope: 'account:1',
        scope_id: 'scope-claude',
        credential_source: { kind: 'official_client_home', client: 'claude_code', home: '/home/a' },
        runtime_ids: ['claude_one.opus', 'claude_one.sonnet'],
        credential_state: 'configured',
        providers: [{ id: 'claude_one', display_name: 'Claude Max' }],
        state: 'reported',
        windows: [
          {
            limit_id: '5h',
            model_group: { index: 0, count: 2 },
            window: { kind: 'five_hour' },
            utilization: { unit: 'fraction', value: 0.67 },
            resets_at: 1_700_003_600,
            observed_at: 1_700_000_000,
            source: 'claude_code.rate_limit_event',
            role: 'gates_model_calls',
          },
          {
            limit_id: null,
            model_group: null,
            window: { kind: 'duration_minutes', minutes: 90 },
            utilization: { unit: 'credit_unlimited' },
            resets_at: null,
            observed_at: 1_700_000_000,
            source: 'openrouter.credits',
            role: 'counts_other_use',
          },
          {
            limit_id: 'bal',
            model_group: null,
            window: { kind: 'own_limit', limit: 'BALANCE', label: 'account balance' },
            utilization: { unit: 'credit_balance', currency: 'USD', total: 100, remaining: 42.5 },
            resets_at: null,
            observed_at: 1_700_000_000,
            source: 'deepseek.balance',
            role: 'unclassified_limit',
          },
          {
            limit_id: 'ov',
            model_group: null,
            window: { kind: 'seven_day' },
            utilization: { unit: 'credit_overage', in_use: true },
            resets_at: null,
            observed_at: 1_700_000_000,
            source: 'antigravity.usage',
            role: 'gates_model_calls',
          },
          {
            limit_id: 'usd',
            model_group: null,
            window: { kind: 'provider_label', label: 'spend' },
            utilization: { unit: 'usd', value: 12.5, limit: 50 },
            resets_at: null,
            observed_at: 1_700_000_000,
            source: 'openrouter.key',
            role: 'gates_model_calls',
          },
          {
            limit_id: 'pct',
            model_group: null,
            window: { kind: 'five_hour' },
            utilization: { unit: 'percent', value: 85 },
            resets_at: null,
            observed_at: 1_700_000_000,
            source: 'codex.account_rate_limits_read',
            role: 'gates_model_calls',
          },
          {
            limit_id: 'ret',
            model_group: null,
            window: { kind: 'seven_day' },
            utilization: { unit: 'credit_retracted' },
            resets_at: null,
            observed_at: 1_700_000_000,
            source: 'muse.usage',
            role: 'counts_other_use',
          },
          {
            limit_id: null,
            model_group: null,
            window: { kind: 'provider_label', label: 'booster credit balance' },
            utilization: { unit: 'credit_balance', currency: 'CNY', total: 175, remaining: 103.37 },
            resets_at: null,
            observed_at: 1_700_000_000,
            source: 'kimi_coding.usages',
            role: 'display_only_credit',
          },
        ],
        standing: { state: 'deferred', cause: 'window', until: 1_700_003_600, until_by: 'provider' },
        account_fact_noted_at: null,
      },
      {
        scope: 'account:2',
        scope_id: 'scope-openrouter',
        credential_source: { kind: 'env', name: 'OPENROUTER_API_KEY' },
        runtime_ids: ['openrouter.gpt'],
        credential_state: 'configured',
        providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
        state: 'reported_no_windows',
        observed_at: 1_700_000_500,
        source: 'openrouter.credits',
        windows: [],
        standing: { state: 'blocked_account', cause: 'payment', until: 1_700_001_400, until_by: 'masc' },
        account_fact_noted_at: 1_700_000_500,
      },
      {
        scope: 'account:3',
        scope_id: 'scope-silent',
        credential_source: { kind: 'file', path: '/etc/masc/key' },
        runtime_ids: [],
        credential_state: 'not_required',
        providers: [{ id: 'ollama', display_name: 'Ollama' }],
        state: 'not_reported_since_start',
        windows: [],
        standing: null,
        account_fact_noted_at: null,
      },
    ]

    const calls: Array<{ url: string; method: string }> = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      calls.push({ url, method: init?.method ?? 'GET' })
      if (isRuntimeAccountsGqlUrl(url)) {
        return jsonResponse(runtimeAccountsGqlBody(fixtures, 1_700_000_000))
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const obs = await loadRuntimeAccounts('manual')
    expect(obs.kind).toBe('value')
    if (obs.kind !== 'value') return
    expect(obs.data.provider_usage_windows_since).toBe(1_700_000_000)
    expect(obs.data.provider_usage_windows).toEqual(fixtures)
    expect(calls).toHaveLength(1)
    expect(calls[0]?.method).toBe('GET')
    expect(calls[0]?.url).toContain('/graphql?query=')
    expect(calls[0]?.url).toContain('operationName=OperatorAccountsReadRuntimeAccountsQuery')
  })

  it('triggers role re-check when Query.runtimeAccounts returns GraphQL FORBIDDEN', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin-1' })
    const seen: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seen.push(url)
      if (url.startsWith('/api/v1/auth/whoami')) {
        return jsonResponse({ principal: { kind: 'human', id: 'acct-admin-1' }, role: 'worker' })
      }
      if (isRuntimeAccountsGqlUrl(url)) {
        return jsonResponse(runtimeAccountsForbiddenGqlBody('Admin permission required'))
      }
      return jsonResponse({}, 404)
    }) as typeof fetch

    const obs = await loadRuntimeAccounts('manual')
    expect(obs.kind).toBe('failed')
    if (obs.kind === 'failed') {
      expect(obs.error.kind).toBe('forbidden')
      expect(obs.error.status).toBe(403)
      expect(obs.error.message).toBe('Admin permission required')
    }
    await vi.waitFor(() => {
      expect(seen.some((u) => u.startsWith('/api/v1/auth/whoami'))).toBe(true)
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
    })
  })

  it('skips sending Query.runtimeAccounts when the caller is not Admin', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const fetchMock = vi.fn()
    globalThis.fetch = fetchMock as typeof fetch

    const obs = await loadRuntimeAccounts('manual')
    expect(obs.kind).toBe('absent')
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('fails closed on unknown enum or union variants in mapRuntimeAccountsData', () => {
    const badCred = mapRuntimeAccountsData([
      {
        label: 'account:1',
        scopeId: 's1',
        credentialSource: { __typename: '%other' },
        runtimeIds: [],
        credentialState: 'CONFIGURED',
        providers: [],
        usage: { __typename: 'RuntimeAccountUsageNotReported', since: 1000 },
        standing: null,
        accountFactNotedAt: null,
      },
    ])
    expect(badCred.ok).toBe(false)
    if (!badCred.ok) expect(badCred.error.kind).toBe('decode')

    const badGroup = mapRuntimeAccountsData([
      {
        label: 'account:1',
        scopeId: 's1',
        credentialSource: { __typename: 'RuntimeAccountCredentialProviderRow', provider: 'p' },
        runtimeIds: [],
        credentialState: 'CONFIGURED',
        providers: [],
        usage: {
          __typename: 'RuntimeAccountUsageReported',
          windows: [
            {
              limitId: null,
              modelGroup: { index: 2, count: 2 },
              window: { __typename: 'UsageWindowKindNamed', name: 'FIVE_HOUR' },
              utilization: { __typename: 'UsageUtilizationFraction', fraction: 0.5 },
              resetsAt: null,
              observedAt: 1000,
              source: 'ANTIGRAVITY_USAGE_READ',
              role: 'GATES_MODEL_CALLS',
            },
          ],
        },
        standing: null,
        accountFactNotedAt: null,
      },
    ])
    expect(badGroup.ok).toBe(false)
    if (!badGroup.ok) expect(badGroup.error.kind).toBe('decode')
  })
})
