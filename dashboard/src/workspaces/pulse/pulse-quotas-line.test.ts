import { describe, expect, it } from 'vitest'
import { observedFailed, observedLoading, observedValue } from '../../core/resource-cache'
import type { KeeperActiveTurn } from '../keepers/types'
import { decodeRuntimeMetrics24h } from '../runtime/quota-scope-view'
import { standingOf } from '../runtime/runtime-standing.test-fixture'
import type { KeeperTurnRead } from '../runtime/running-turns-view'
import {
  formatUsd,
  type ProviderUsageScope,
  type RuntimeAccountsPayload,
  type RuntimeResolvedPayload,
  type RuntimeStanding,
} from '../runtime/types'
import { pulseQuotasLine, type PulseOperatorReads, type PulseQuotasPart } from './pulse-quotas-line'

const open = (ownerKey: string): KeeperTurnRead => ({
  status: 'ok',
  active: { lane: 'main', owner_key: ownerKey, started_at_unix: 100, preview: null } satisfies KeeperActiveTurn,
})

const turns = observedValue(new Map<string, KeeperTurnRead>([
  ['alpha', open('a')],
  ['beta', open('b')],
  ['idle', { status: 'ok', active: null }],
  ['gone', { status: 'unavailable', active: null }],
]))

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
  }
}

const accounts = (scopes: readonly ProviderUsageScope[]): RuntimeAccountsPayload => ({
  generated_at_iso: '2026-12-11T00:00:00Z',
  source: 'test',
  provider_usage_windows_since: 0,
  provider_usage_windows: scopes,
})

const resolved: RuntimeResolvedPayload = {
  config_path: null,
  default_route: null,
  default_runtime: null,
  runtimes: [],
  lanes: [{ id: 'main', declared: true, runtime_ids: ['cc.work', 'cc.key'] }],
  exact_lanes: { state: 'read', lanes: [{ id: 'exact', runtime_ids: ['api.exact'] }] },
  assignments: [],
}

const metrics = (costs: readonly (number | null)[]) => decodeRuntimeMetrics24h({
  history: {
    state: 'ready',
    window_minutes: 1440,
    observed_at: 1_000,
    runtimes: costs.map((cost, i) => ({ runtime_id: `rt-${i}`, entry_count: 1, total_cost_usd: cost })),
  },
})

const operator = (over: Partial<PulseOperatorReads> = {}): PulseOperatorReads => ({
  accounts: observedValue(accounts([
    account('work', ['cc.work'], standingOf('verified')),
    account('exact', ['api.exact'], standingOf('verified')),
    account('key', ['cc.key'], standingOf('blocked_account', 'key_missing')),
    // No lane holds this one, so Quotas · 지금 lists it last and does not
    // count it as usable.
    account('spare', ['zai.spare'], standingOf('verified')),
  ])),
  resolved: observedValue(resolved),
  metrics: observedValue(metrics([1.25, null, 0.5])),
  ...over,
})

const text = (parts: readonly PulseQuotasPart[]) => parts.map((p) => `${p.label} ${p.text}`).join(' · ')
const part = (parts: readonly PulseQuotasPart[], key: PulseQuotasPart['key']) => parts.find((p) => p.key === key)

describe('Pulse Quotas line (RFC quotas D10)', () => {
  it('counts the open turns, the usable and blocked accounts of a lane, and the day cost', () => {
    const parts = pulseQuotasLine(turns, operator())
    expect(text(parts)).toBe(`턴 열림 2 · 쓸 수 있는 계정 2 · 막힘 1 · 24h 비용 ${formatUsd(1.75)}`)
    expect(part(parts, 'blocked_accounts')?.tone).toBe('warn')
    expect(part(parts, 'usable_accounts')?.tone).toBe('plain')
  })

  it('shows a member the open turns alone', () => {
    expect(text(pulseQuotasLine(turns, null))).toBe('턴 열림 2')
  })

  it('says a read is loading or failed instead of counting zero', () => {
    const parts = pulseQuotasLine(observedLoading(), operator({
      resolved: observedFailed({ kind: 'server', status: 500, code: null, message: 'boom', retryable: true }),
    }))
    expect(part(parts, 'open_turns')?.text).toBe('불러오는 중…')
    expect(part(parts, 'usable_accounts')).toMatchObject({ text: '오류', failure: 'boom' })
    expect(part(parts, 'blocked_accounts')?.tone).toBe('plain')
  })

  it('warns when no account is usable', () => {
    const parts = pulseQuotasLine(turns, operator({
      accounts: observedValue(accounts([account('key', ['cc.key'], standingOf('blocked', 'connection'))])),
    }))
    expect(part(parts, 'usable_accounts')).toMatchObject({ text: '0', tone: 'warn' })
  })

  it('tells an unread day from a day no runtime reported a cost for', () => {
    expect(part(pulseQuotasLine(turns, operator({ metrics: observedValue(metrics([null])) })), 'cost_24h')?.text)
      .toBe('미보고')
    expect(part(pulseQuotasLine(turns, operator({ metrics: observedValue(decodeRuntimeMetrics24h({})) })), 'cost_24h')?.text)
      .toBe('읽지 못함')
  })
})
