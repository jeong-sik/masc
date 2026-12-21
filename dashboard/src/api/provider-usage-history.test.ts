import { afterEach, describe, expect, it, vi } from 'vitest'
import providerUsageHistoryArtifact from '../__generated__/ProviderUsageHistoryReadQuery.graphql'
import {
  decodeProviderUsageHistoryResult,
  fetchProviderUsageHistory,
  type ProviderUsageHistoryRelayResult,
} from './provider-usage-history'
import { compactGraphqlQuery, GRAPHQL_GET_URL_LIMIT } from '../core/graphql-request'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'
import { persistedText } from '../test-support/persisted-documents'
import {
  isProviderUsageHistoryGqlUrl,
  providerUsageHistoryFromLegacy,
  providerUsageHistoryUnavailableGqlBody,
  runtimeAccountsForbiddenGqlBody,
} from '../test-support/runtime-accounts-graphql'

type ReadyResult = Extract<ProviderUsageHistoryRelayResult, { readonly __typename: 'ProviderUsageHistoryReady' }>
type RelayPoint = ReadyResult['points'][number]

function ready(points: readonly RelayPoint[], extra: Partial<ReadyResult> = {}): ReadyResult {
  return {
    __typename: 'ProviderUsageHistoryReady',
    days: 7,
    generatedAt: 1_800_000_000,
    sampling: 'latest_provider_report_per_utc_day',
    unreadableReports: 2,
    reportedNoWindows: [{ scopeId: 'provider:zai', observedAt: 1_799_990_000 }],
    points,
    ...extra,
  }
}

const basePoint: RelayPoint = {
  scopeId: 'provider:claude_one',
  source: 'anthropic.oauth_usage',
  kind: 'five_hour',
  limitId: null,
  observedAt: 1_799_999_000,
  resetsAt: 1_800_003_600,
  unit: 'FRACTION',
  value: null,
  limit: null,
  currency: null,
  total: null,
  remaining: null,
  inUse: null,
}

afterEach(() => {
  resetRelayEnvironmentForTest()
  vi.unstubAllGlobals()
})

describe('decodeProviderUsageHistoryResult', () => {
  it('decodes every unit the history writes into its own utilization variant', () => {
    const parsed = decodeProviderUsageHistoryResult(ready([
      { ...basePoint, unit: 'FRACTION', value: 0.4 },
      { ...basePoint, unit: 'PERCENT', value: 100 },
      { ...basePoint, unit: 'USD', value: 3.5, limit: null },
      { ...basePoint, unit: 'CREDIT_BALANCE', currency: 'USD', total: null, remaining: 0 },
      { ...basePoint, unit: 'CREDIT_UNLIMITED', resetsAt: null, limitId: 'weekly' },
      { ...basePoint, unit: 'CREDIT_OVERAGE', inUse: true, resetsAt: null },
    ]))
    if (parsed.state !== 'ready') throw new Error('expected ready')
    expect(parsed.points.map(p => p.utilization)).toEqual([
      { unit: 'fraction', value: 0.4 },
      { unit: 'percent', value: 100 },
      { unit: 'usd', value: 3.5, limit: null },
      { unit: 'credit_balance', currency: 'USD', total: null, remaining: 0 },
      { unit: 'credit_unlimited' },
      { unit: 'credit_overage', in_use: true },
    ])
    expect(parsed.points[4]).toMatchObject({ resets_at: null, limit_id: 'weekly' })
    expect(parsed.undecodable_points).toBe(0)
    expect(parsed.unreadable_reports).toBe(2)
    expect(parsed.reported_no_windows).toEqual([{ scope_id: 'provider:zai', observed_at: 1_799_990_000 }])
  })

  it('counts a reading it cannot read (including %future added value) instead of drawing it as zero use', () => {
    const parsed = decodeProviderUsageHistoryResult(ready([
      { ...basePoint, unit: 'FRACTION', value: 0.4 },
      { ...basePoint, unit: 'FRACTION', value: null },
      { ...basePoint, unit: '%future added value' },
      { ...basePoint, unit: 'USD', value: 1, limit: Number.NaN },
      { ...basePoint, unit: 'PERCENT', value: 5, resetsAt: Number.POSITIVE_INFINITY },
      { ...basePoint, scopeId: '', unit: 'PERCENT', value: 5 },
    ]))
    if (parsed.state !== 'ready') throw new Error('expected ready')
    expect(parsed.points).toHaveLength(1)
    expect(parsed.undecodable_points).toBe(5)
  })

  it('keeps the server unavailable answer and fails closed on invalid envelopes or %other', () => {
    expect(
      decodeProviderUsageHistoryResult({
        __typename: 'ProviderUsageHistoryUnavailable',
        reason: 'store unavailable',
      }),
    ).toEqual({ state: 'unavailable', reason: 'store unavailable' })
    expect(() =>
      decodeProviderUsageHistoryResult({
        __typename: 'ProviderUsageHistoryUnavailable',
        reason: '',
      }),
    ).toThrow('reason')
    expect(() =>
      decodeProviderUsageHistoryResult(ready([], { unreadableReports: -1 })),
    ).toThrow('unreadableReports')
    expect(() =>
      decodeProviderUsageHistoryResult({ __typename: '%other' }),
    ).toThrow('unknown ProviderUsageHistoryResult variant')
  })
})

describe('fetchProviderUsageHistory', () => {
  it('stays well under 7,500B GET URL limit, selects zero bare id, and handles Ready/Unavailable/FORBIDDEN', async () => {
    const text = persistedText(providerUsageHistoryArtifact)
    expect(text).not.toMatch(/\bid\b/)
    const url = `/graphql?query=${encodeURIComponent(compactGraphqlQuery(text))}&variables=${encodeURIComponent(JSON.stringify({ days: 14 }))}`
    expect(url.length).toBeLessThanOrEqual(GRAPHQL_GET_URL_LIMIT)

    const readyFetch = vi.fn(async (input: RequestInfo | URL) => {
      expect(isProviderUsageHistoryGqlUrl(String(input), 14)).toBe(true)
      return new Response(
        JSON.stringify(
          providerUsageHistoryFromLegacy({
            days: 14,
            generated_at: 1_800_000_000,
            sampling: 'latest_provider_report_per_utc_day',
            unreadable_reports: 0,
            reported_no_windows: [],
            points: [{
              scope_id: 'provider:claude_one',
              source: 'anthropic.oauth_usage',
              kind: 'five_hour',
              limit_id: null,
              observed_at: 1_799_999_000,
              resets_at: null,
              unit: 'percent',
              value: 42,
            }],
          }),
        ),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      )
    })
    const res = await fetchProviderUsageHistory(14, { fetchImpl: readyFetch as unknown as typeof fetch })
    expect(res.ok).toBe(true)
    if (res.ok && res.value.state === 'ready') {
      expect(res.value.days).toBe(14)
      expect(res.value.points).toHaveLength(1)
    }

    const unavailRes = await fetchProviderUsageHistory(7, {
      fetchImpl: vi.fn(async () =>
        new Response(JSON.stringify(providerUsageHistoryUnavailableGqlBody('no journal')), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }),
      ) as unknown as typeof fetch,
    })
    expect(unavailRes).toEqual({ ok: true, value: { state: 'unavailable', reason: 'no journal' } })

    const forbiddenRes = await fetchProviderUsageHistory(7, {
      fetchImpl: vi.fn(async () =>
        new Response(JSON.stringify(runtimeAccountsForbiddenGqlBody('admin only')), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }),
      ) as unknown as typeof fetch,
    })
    expect(forbiddenRes).toMatchObject({ ok: false, error: { kind: 'forbidden', status: 403 } })
  })
})
