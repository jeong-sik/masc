import { act, render } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { observedFailed, observedLoading, observedValue, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import type { RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'
import { readyRuntimeMetrics } from '../../test-support/runtime-metrics'
import { enrichQuotaScopes } from '../runtime/quota-scope-view'
import { NowAccountStandings } from '../runtime/quotas-now-accounts'
import { standingOf, UNVERIFIED } from '../runtime/runtime-standing.test-fixture'
import {
  formatUsd,
  type ProviderUsageScope,
  type RuntimeAccountsPayload,
  type RuntimeExactLanes,
  type RuntimeResolvedPayload,
  type RuntimeStanding,
} from '../runtime/types'
import {
  pulseQuotasLine,
  type PulseLateReads,
  type PulseOperatorReads,
  type PulseQuotasPart,
} from './pulse-quotas-line'

const NOW = 1_700_000_000
const ON_TIME: PulseLateReads = { accounts: false, metrics: false }
const REFUSED = { kind: 'server', status: 500, code: null, message: 'boom', retryable: true } as const

function account(id: string, runtimeIds: readonly string[], standing: RuntimeStanding | null): ProviderUsageScope {
  return {
    scope: id,
    scope_id: id,
    credential_source: { kind: 'provider_row', provider: id },
    runtime_ids: runtimeIds,
    credential_state: 'configured',
    providers: [{ id, display_name: id }],
    state: 'not_reported_since_start',
    windows: [],
    standing,
    account_fact_noted_at: null,
  }
}

const accounts = (scopes: readonly ProviderUsageScope[]): RuntimeAccountsPayload => ({
  generated_at_iso: '2026-12-11T00:00:00Z',
  source: 'test',
  provider_usage_windows_since: 0,
  provider_usage_windows: scopes,
})

const resolvedWith = (exact_lanes: RuntimeExactLanes): RuntimeResolvedPayload => ({
  runtimes: [],
  lanes: [{ id: 'main', runtime_ids: ['cc.work', 'cc.key', 'cc.new'], order: 'fixed' }],
  exact_lanes,
  assignments: [],
})
const resolved = resolvedWith({ state: 'read', lanes: [{ id: 'exact', runtime_ids: ['api.exact'] }] })

const SCOPES = [
  account('work', ['cc.work'], standingOf('verified')),
  account('exact', ['api.exact'], standingOf('verified')),
  account('key', ['cc.key'], standingOf('blocked_account', 'key_missing')),
  account('new', ['cc.new'], UNVERIFIED),
  // No lane holds this one, so 「지금 실행」 lists it last and does not
  // count it as usable.
  account('spare', ['zai.spare'], standingOf('verified')),
]

const metrics = (costs: readonly (number | null)[]) => readyRuntimeMetrics({
  observedAt: 1_000,
  runtimes: costs.map((cost, i) => ({ runtime_id: `rt-${i}`, entry_count: 1, buckets: [{ ts_start: 0, total_cost_usd: cost }] })),
})

const operator = (over: Partial<PulseOperatorReads> = {}): PulseOperatorReads => ({
  accounts: observedValue(accounts(SCOPES)),
  resolved: observedValue(resolved),
  metrics: observedValue(metrics([1.25, null, 0.5])),
  ...over,
})

/** A value kept through a refresh that failed. */
const retained = <T>(data: T): Observed<T> =>
  ({ kind: 'value', data, stale: true, updatedAt: 0, refreshError: REFUSED })

const text = (parts: readonly PulseQuotasPart[]) => parts.map((p) => `${p.label} ${p.text}`).join(' · ')
const part = (parts: readonly PulseQuotasPart[], key: PulseQuotasPart['key']) => parts.find((p) => p.key === key)!

describe('Pulse Quotas line (RFC quotas D10)', () => {
  it('counts the usable and blocked accounts of a lane, and the day cost', () => {
    const parts = pulseQuotasLine(operator(), ON_TIME)
    expect(text(parts)).toBe(`쓸 수 있는 계정 3 · 막힘 1 · 24h 비용 ${formatUsd(1.75)}`)
    expect(part(parts, 'blocked_accounts').tone).toBe('warn')
    // After a restart no account has answered yet, and each is called all the same.
    const restarted = pulseQuotasLine(operator({ accounts: observedValue(accounts([SCOPES[3]!])) }), ON_TIME)
    expect(part(restarted, 'usable_accounts')).toMatchObject({ text: '1', tone: 'plain' })
  })

  it('says a read is loading or failed instead of counting zero', () => {
    const parts = pulseQuotasLine(operator({ resolved: observedFailed(REFUSED), metrics: observedLoading() }), ON_TIME)
    expect(part(parts, 'cost_24h').text).toBe('불러오는 중…')
    expect(part(parts, 'usable_accounts')).toMatchObject({ text: '오류', note: 'boom', mark: null })
    expect(part(parts, 'blocked_accounts').tone).toBe('plain')
  })

  it('says it compared Keeper lanes only when the Exact lanes were not read', () => {
    const parts = pulseQuotasLine(
      operator({ resolved: observedValue(resolvedWith({ state: 'unavailable', reason: 'registry offline' })) }),
      ON_TIME,
    )
    expect(part(parts, 'usable_accounts')).toMatchObject({
      text: '2',
      tone: 'warn',
      note: '내부 작업의 모델을 읽지 못해 Keeper가 쓰는 순서만 비교했습니다 · registry offline',
    })
  })

  it('marks the parts whose read failed to refresh or stayed late, and keeps the last value', () => {
    const failedRefresh = pulseQuotasLine(operator({
      accounts: retained(accounts(SCOPES)),
      metrics: retained(metrics([2])),
    }), ON_TIME)
    expect(part(failedRefresh, 'usable_accounts')).toMatchObject({ text: '3', mark: '갱신 실패', note: 'boom' })
    expect(part(failedRefresh, 'blocked_accounts').mark).toBe('갱신 실패')
    expect(part(failedRefresh, 'cost_24h')).toMatchObject({ text: formatUsd(2), mark: '갱신 실패', note: 'boom' })

    const late = pulseQuotasLine(operator(), { accounts: false, metrics: true })
    expect(part(late, 'cost_24h').mark).toBe('지연됨')
    expect(part(late, 'usable_accounts').mark).toBeNull()
  })

  it('tells a day without calls, a day no runtime reported a cost for, and an unread day apart', () => {
    const cost = (m: RuntimeMetrics24hSnapshot) =>
      part(pulseQuotasLine(operator({ metrics: observedValue(m) }), ON_TIME), 'cost_24h')
    expect(cost(metrics([])).text).toBe('호출 없음')
    expect(cost(metrics([null])).text).toBe('미보고')
    expect(cost({ state: 'unavailable', reason: 'store_down' }))
      .toMatchObject({ text: '읽지 못함', note: 'store_down' })
  })
})

describe('Pulse Quotas line against 「지금 실행」', () => {
  let host: HTMLElement | null = null
  afterEach(() => {
    if (host !== null) {
      render(null, { container: host })
      host.remove()
      host = null
    }
  })

  // The now tab draws one row per account in its groups. The line counts the
  // ones that are called, seen to answer or not yet, and the ones that are 막힘.
  const nowTabCounts = (resolvedDoc: RuntimeResolvedPayload) => {
    const target = document.createElement('div')
    document.body.appendChild(target)
    host = target
    const enriched = enrichQuotaScopes({
      scopes: SCOPES,
      accountEmails: new Map(),
      runtimes: [],
      lanes: resolvedDoc.lanes,
      assignments: [],
      nowUnix: NOW,
    })
    act(() => {
      render(html`
        <${NowAccountStandings}
          resolved=${{ kind: 'ready', data: resolvedDoc }}
          accounts=${{ kind: 'ready', data: enriched }}
          accountEmails=${new Map()}
          nowUnix=${NOW}
          canManageHost=${true}
          onNavigate=${() => {}}
        />
      `, { container: target })
    })
    // One `.qo-now-acct` per account; its standing and settings carry
    // testids of their own under the same prefix.
    const rows = (group: string) =>
      target.querySelectorAll(`[data-testid="qo-now-${group}"] .qo-now-acct`).length
    return { usable: String(rows('verified') + rows('unverified')), blocked: String(rows('blocked')) }
  }

  it.each([
    ['every lane read', resolved],
    ['the Exact lanes unread', resolvedWith({ state: 'unavailable', reason: 'registry offline' })],
  ])('shows the counts 「지금 실행」 lists, with %s', (_, resolvedDoc) => {
    const parts = pulseQuotasLine(operator({ resolved: observedValue(resolvedDoc) }), ON_TIME)
    const now = nowTabCounts(resolvedDoc)
    expect(part(parts, 'usable_accounts').text).toBe(now.usable)
    expect(part(parts, 'blocked_accounts').text).toBe(now.blocked)
  })
})
