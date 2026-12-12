import { describe, expect, it } from 'vitest'
import { WireParseError } from '../../lib/wire-schema'
import { parseRuntimeAccountsResponse } from './runtime-accounts'

const window5h = {
  limit_id: null,
  window: { kind: 'five_hour' },
  utilization: { unit: 'fraction', value: 0.67 },
  resets_at: null,
  observed_at: 1_100,
  source: 'claude_code.rate_limit_event',
  role: 'gates_model_calls',
} as const

const claudeAccount = {
  scope: 'account:1',
  scope_id: 'scope-claude-one',
  credential_source: { kind: 'official_client_home', client: 'claude_code', home: '/home/op/.claude-one' },
  runtime_ids: ['claude_one.opus', 'claude_one.sonnet'],
  credential_state: 'client_managed',
  providers: [{ id: 'claude_one', display_name: 'Claude · one' }],
  state: 'reported',
  windows: [window5h],
  standing: { state: 'verified', cause: null, until: null, until_by: null },
} as const

function accountsWith(rows: readonly unknown[]) {
  return {
    generated_at_iso: '2026-12-03T00:00:00Z',
    source: 'runtime.toml',
    provider_usage_windows_since: 1_000,
    provider_usage_windows: rows,
  }
}

function accountWithWindow(utilization: Record<string, unknown>) {
  return {
    ...claudeAccount,
    windows: [{ ...window5h, window: { kind: 'provider_label', label: 'credit' }, utilization }],
  }
}

describe('runtime-accounts schema', () => {
  it('decodes an account with where its credential lives and the runtimes that use it', () => {
    const parsed = parseRuntimeAccountsResponse(accountsWith([
      claudeAccount,
      {
        scope: 'account:2',
        scope_id: 'scope-codex-two',
        credential_source: { kind: 'env', name: 'CODEX_TWO_API_KEY' },
        runtime_ids: ['codex_two.gpt'],
        credential_state: 'configured',
        providers: [{ id: 'codex_two', display_name: 'Codex · two' }],
        state: 'not_reported_since_start',
        windows: [],
        standing: { state: 'blocked_account', cause: 'request', until: null, until_by: null },
      },
    ]))
    expect(parsed.provider_usage_windows_since).toBe(1_000)
    expect(parsed.provider_usage_windows[0]?.credential_source)
      .toEqual({ kind: 'official_client_home', client: 'claude_code', home: '/home/op/.claude-one' })
    expect(parsed.provider_usage_windows[0]?.runtime_ids).toEqual(['claude_one.opus', 'claude_one.sonnet'])
    expect(parsed.provider_usage_windows[0]?.windows[0]?.utilization).toEqual({ unit: 'fraction', value: 0.67 })
    // No report stays no report: it is not a zero reading.
    expect(parsed.provider_usage_windows[1]?.state).toBe('not_reported_since_start')
    expect(parsed.provider_usage_windows[1]?.windows).toEqual([])
  })

  it('keeps a model group on its own window and rejects an invalid index', () => {
    const read = (model_group: unknown) => parseRuntimeAccountsResponse(accountsWith([{
      ...claudeAccount,
      windows: [{ ...window5h, source: 'antigravity.usage', model_group }],
    }])).provider_usage_windows[0]?.windows[0]?.model_group
    expect(read({ index: 1, count: 2 })).toEqual({ index: 1, count: 2 })
    expect(read(null)).toBeNull()
    expect(() => read({ index: 2, count: 2 })).toThrow(WireParseError)
    expect(() => read({ index: 0, count: 0 })).toThrow(WireParseError)
  })

  it.each([
    { kind: 'env', name: 'ZAI_API_KEY' },
    { kind: 'file', path: '/srv/keys/openrouter' },
    { kind: 'official_client_home', client: 'codex', home: '/home/op/.codex' },
    { kind: 'provider_row', provider: 'glm-coding' },
  ])('accepts credential source %j', (credential_source) => {
    const parsed = parseRuntimeAccountsResponse(accountsWith([{ ...claudeAccount, credential_source }]))
    expect(parsed.provider_usage_windows[0]?.credential_source).toEqual(credential_source)
  })

  it('rejects a credential source the dashboard does not know', () => {
    expect(() => parseRuntimeAccountsResponse(accountsWith([{
      ...claudeAccount, credential_source: { kind: 'keychain', item: 'claude' },
    }]))).toThrow(WireParseError)
  })

  it.each(['scope_id', 'credential_source', 'runtime_ids', 'credential_state'] as const)(
    'rejects an account without %s instead of guessing it',
    (field) => {
      const { [field]: _dropped, ...row } = claudeAccount
      expect(() => parseRuntimeAccountsResponse(accountsWith([row]))).toThrow(WireParseError)
    },
  )

  it('rejects an unknown account state', () => {
    expect(() => parseRuntimeAccountsResponse(accountsWith([{ ...claudeAccount, state: 'available' }])))
      .toThrow(WireParseError)
  })

  it.each([20, null])('retains USD usage with its reported cap %s', (limit) => {
    const utilization = { unit: 'usd', value: 5.125, limit }
    const parsed = parseRuntimeAccountsResponse(accountsWith([accountWithWindow(utilization)]))
    expect(parsed.provider_usage_windows[0]?.windows[0]?.utilization).toEqual(utilization)
  })

  it.each([
    { unit: 'credit_balance', currency: 'USD', total: 100.5, remaining: 74.75 },
    { unit: 'credit_balance', currency: 'CNY', total: null, remaining: 0 },
    { unit: 'credit_unlimited' },
    { unit: 'credit_overage', in_use: true },
    { unit: 'credit_overage', in_use: false },
    { unit: 'credit_retracted' },
  ])('retains a reported Credit balance without inventing usage: %j', (utilization) => {
    const parsed = parseRuntimeAccountsResponse(accountsWith([accountWithWindow(utilization)]))
    expect(parsed.provider_usage_windows[0]?.windows[0]?.utilization).toEqual(utilization)
  })

  it('rejects an unknown utilization unit instead of treating it as zero Credit', () => {
    expect(() => parseRuntimeAccountsResponse(accountsWith([
      accountWithWindow({ unit: 'credits', total: null, remaining: 0 }),
    ]))).toThrow(WireParseError)
  })

  it('keeps the standing the server gave an account, and null for an account no runtime uses', () => {
    const parsed = parseRuntimeAccountsResponse(accountsWith([
      { ...claudeAccount, standing: { state: 'deferred', cause: 'window', until: 2_000, until_by: 'provider' } },
      { ...claudeAccount, scope: 'account:2', runtime_ids: [], standing: null },
    ]))
    expect(parsed.provider_usage_windows.map((row) => row.standing)).toEqual([
      { state: 'deferred', cause: 'window', until: 2_000, until_by: 'provider' },
      null,
    ])
  })

  it('rejects an account row without its standing: the dashboard has no verdict of its own', () => {
    const { standing: _standing, ...row } = claudeAccount
    expect(() => parseRuntimeAccountsResponse(accountsWith([row]))).toThrow(WireParseError)
  })

  it('rejects a document without the reading start time', () => {
    const { provider_usage_windows_since: _since, ...body } = accountsWith([claudeAccount])
    expect(() => parseRuntimeAccountsResponse(body)).toThrow(WireParseError)
  })
})
