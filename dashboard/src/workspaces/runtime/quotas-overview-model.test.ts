import { describe, expect, it } from 'vitest'
import type { ProviderAdmissionPool } from '../../api/schemas/runtime-resolved'
import {
  accountNames,
  keeperRuntimeIds,
  limitView,
  poolView,
  runtimeStanding,
  splitStandings,
  standingCount,
  windowLengthLabel,
} from './quotas-overview-model'
import type {
  ProviderUsageScope,
  ProviderUsageWindow,
  RuntimeAssignment,
  RuntimeLaneSnapshot,
  RuntimeResolution,
} from './types'

const NOW = 1_794_500_000
const HOUR = 3600

function runtime(id: string, extra: Partial<RuntimeResolution> = {}): RuntimeResolution {
  return {
    id,
    provider: 'provider',
    provider_id: 'provider',
    model: `model-${id}`,
    effective_max_context: 128_000,
    max_context_source: 'capability',
    max_output_tokens: null,
    is_local: false,
    is_default: false,
    quota_rest: null,
    ...extra,
  }
}

function window(extra: Partial<ProviderUsageWindow> = {}): ProviderUsageWindow {
  return {
    limit_id: null,
    window: { kind: 'five_hour' },
    utilization: { unit: 'percent', value: 40 },
    resets_at: NOW + 2 * HOUR,
    observed_at: NOW - 60,
    source: 'fixture',
    role: 'gates_model_calls',
    ...extra,
  }
}

function scope(id: string, extra: Partial<ProviderUsageScope> = {}): ProviderUsageScope {
  return {
    scope: `account:${id}`,
    scope_id: id,
    credential_source: { kind: 'env', name: `${id.toUpperCase()}_KEY` },
    runtime_ids: [],
    credential_state: 'configured',
    providers: [{ id: `provider-${id}`, display_name: `Provider ${id}` }],
    state: 'reported',
    windows: [],
    ...extra,
  }
}

describe('runtime standing', () => {
  it('names the first reason a runtime cannot answer', () => {
    const resting = { cause: 'provider_quota_refused', reset_stated: true, until: NOW + 600 } as const
    expect(runtimeStanding(runtime('a'), NOW)).toBe('usable')
    expect(runtimeStanding(runtime('a', { credential_state: 'missing', quota_rest: resting }), NOW)).toBe('no_key')
    expect(runtimeStanding(runtime('a', { credential_state: 'unconfigured' }), NOW)).toBe('no_key')
    expect(runtimeStanding(runtime('a', { credential_refused_at: NOW - 60, quota_rest: resting }), NOW))
      .toBe('credential_refused')
    expect(runtimeStanding(runtime('a', { quota_rest: resting, rate_limited: true }), NOW)).toBe('resting')
    expect(runtimeStanding(runtime('a', { rate_limited: true, rate_limit_resets_at: NOW + 30 }), NOW))
      .toBe('rate_limited')
  })

  it('counts a rest or a rate limit whose end has passed as over', () => {
    const over = { cause: 'usage_read', reset_stated: true, until: NOW - 1 } as const
    expect(runtimeStanding(runtime('a', { quota_rest: over }), NOW)).toBe('usable')
    expect(runtimeStanding(runtime('a', { rate_limited: true, rate_limit_resets_at: NOW - 1 }), NOW)).toBe('usable')
  })

  it('splits a population into every standing in a fixed order', () => {
    const split = splitStandings([
      runtime('c'),
      runtime('a'),
      runtime('b', { credential_state: 'missing' }),
      runtime('d', { rate_limited: true }),
    ], NOW)
    expect(split.total).toBe(4)
    expect(split.segments.map((s) => [s.standing, s.runtimeIds])).toEqual([
      ['usable', ['a', 'c']],
      ['resting', []],
      ['rate_limited', ['d']],
      ['credential_refused', []],
      ['no_key', ['b']],
    ])
    expect(standingCount(split, 'usable')).toBe(2)
  })

  it('finds the runtimes the lanes of assigned Keepers walk', () => {
    const lanes: RuntimeLaneSnapshot[] = [
      { id: 'lane-a', declared: true, runtime_ids: ['rt-1', 'rt-2'] },
      { id: 'lane-b', declared: true, runtime_ids: ['rt-3'] },
      { id: 'lane-idle', declared: true, runtime_ids: ['rt-9'] },
    ]
    const assignments: RuntimeAssignment[] = [
      { keeper: 'k1', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-a' } },
      { keeper: 'k2', assignment_source: 'default', resolved: { kind: 'lane', id: 'lane-b' } },
      { keeper: 'k3', assignment_source: 'explicit', resolved: { kind: 'lane', id: 'lane-a' } },
      { keeper: 'k4', assignment_source: 'explicit', resolved: { kind: 'missing', id: 'lane-gone' } },
      { keeper: 'k5', assignment_source: 'explicit', resolved: { kind: 'lane', id: null } },
    ]
    expect([...keeperRuntimeIds(lanes, assignments)].sort()).toEqual(['rt-1', 'rt-2', 'rt-3'])
  })
})

describe('remaining limits', () => {
  it('says a window length in words', () => {
    expect(windowLengthLabel({ kind: 'five_hour' })).toBe('5시간')
    expect(windowLengthLabel({ kind: 'seven_day' })).toBe('7일')
    expect(windowLengthLabel({ kind: 'duration_minutes', minutes: 2880 })).toBe('2일')
    expect(windowLengthLabel({ kind: 'duration_minutes', minutes: 120 })).toBe('2시간')
    expect(windowLengthLabel({ kind: 'duration_minutes', minutes: 90 })).toBe('90분')
    expect(windowLengthLabel({ kind: 'provider_label', label: 'monthly' })).toBe('monthly')
  })

  it('names an account by its providers and credential kind, numbering names that repeat', () => {
    const names = accountNames([
      scope('a', { credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/h/1' } }),
      scope('b', { credential_source: { kind: 'official_client_home', client: 'claude-code', home: '/h/2' },
        providers: [{ id: 'provider-a', display_name: 'Provider a' }] }),
      scope('c', { credential_source: { kind: 'file', path: '/keys/c' } }),
      scope('d', { providers: [], credential_source: { kind: 'provider_row', provider: 'd' } }),
    ])
    expect(names.get('a')).toBe('Provider a · 로그인 1')
    expect(names.get('b')).toBe('Provider a · 로그인 2')
    expect(names.get('c')).toBe('Provider c · API 키 파일')
    expect(names.get('d')).toBe('runtime.toml 키')
    for (const name of names.values()) {
      expect(name).not.toMatch(/\/h\/|\/keys\//)
    }
  })

  it('draws a bar for each window that gates model calls, least left first', () => {
    const view = limitView([
      scope('a', { windows: [
        window({ utilization: { unit: 'percent', value: 40 } }),
        window({ window: { kind: 'seven_day' }, utilization: { unit: 'percent', value: 90 }, resets_at: NOW + 3 * 86_400 }),
        window({ window: { kind: 'duration_minutes', minutes: 60 }, utilization: { unit: 'fraction', value: 0.5 } }),
      ] }),
      scope('b', { windows: [window({ utilization: { unit: 'percent', value: 90 }, resets_at: NOW + HOUR })] }),
    ], NOW)
    // Equal shares left: the window that resets first comes first.
    expect(view.bars.map((b) => [b.account, b.window, b.remainingPct])).toEqual([
      ['Provider b · API 키', '5시간', 10],
      ['Provider a · API 키', '7일', 10],
      ['Provider a · API 키', '1시간', 50],
      ['Provider a · API 키', '5시간', 60],
    ])
    expect(view.notes).toEqual([])
  })

  it('names a window by its length, and adds its limit id only beside a window of the same length', () => {
    const view = limitView([
      scope('a', { windows: [
        window({ limit_id: '5h' }),
        window({ window: { kind: 'seven_day' }, limit_id: '7d', utilization: { unit: 'percent', value: 10 } }),
        window({ window: { kind: 'seven_day' }, limit_id: '7d_opus', utilization: { unit: 'percent', value: 20 } }),
        window({ window: { kind: 'provider_label', label: 'balance' }, limit_id: 'balance', utilization: { unit: 'credit_balance', currency: 'USD', total: null, remaining: 3 } }),
      ] }),
    ], NOW)
    expect(view.bars.map((b) => b.window)).toEqual(['5시간', '7일 (7d_opus)', '7일 (7d)'])
    expect(view.notes.map((n) => n.window)).toEqual(['balance'])
  })

  it('says in words every window it does not draw as a bar', () => {
    const view = limitView([
      scope('a', { windows: [
        window({ role: 'counts_other_use', utilization: { unit: 'percent', value: 30 } }),
        window({ role: 'unclassified_limit', utilization: { unit: 'percent', value: 70 }, limit_id: 'opus' }),
        window({ utilization: { unit: 'percent', value: 100 }, resets_at: NOW - 10 }),
        window({ utilization: { unit: 'credit_balance', currency: 'USD', total: null, remaining: 12.5 } }),
        window({ utilization: { unit: 'credit_overage', in_use: true } }),
      ] }),
      scope('silent', { state: 'not_reported_since_start' }),
    ], NOW)
    expect(view.bars).toEqual([])
    expect(view.notes.map((n) => [n.window, n.text])).toEqual([
      ['5시간', '30% 사용 · 모델 호출은 막지 않아요'],
      ['5시간 (opus)', '70% 사용 · 모델 호출을 막는지 몰라요'],
      ['5시간', '리셋 시각이 지났어요 · 새 사용량을 기다려요'],
      ['5시간', expect.stringMatching(/^잔액 /)],
      ['5시간', '추가 크레딧 사용 중'],
    ])
    expect(view.silent).toEqual([{ scopeId: 'silent', account: 'Provider silent · API 키' }])
  })
})

describe('requests running now', () => {
  const pool = (name: string, snapshot: ProviderAdmissionPool['snapshot']): ProviderAdmissionPool => ({
    pool: name,
    scope: 'process_endpoint_credential',
    runtime_ids: [`${name}-rt`],
    snapshot,
  })

  it('puts queued pools first, then the fullest, and unread pools last', () => {
    const view = poolView([
      pool('pool:1', { max_slots: 4, active: 1, available: 3, queue_length: 0 }),
      pool('pool:2', null),
      pool('pool:3', { max_slots: 2, active: 2, available: 0, queue_length: 3 }),
      pool('pool:4', { max_slots: 2, active: 2, available: 0, queue_length: 0 }),
    ])
    expect(view.rows.map((r) => r.pool)).toEqual(['pool:3', 'pool:4', 'pool:1', 'pool:2'])
    expect(view).toMatchObject({ active: 5, max: 8, queue: 3, unread: 1 })
    expect(view.rows.at(-1)).toEqual({ kind: 'unread', pool: 'pool:2', runtimeIds: ['pool:2-rt'] })
  })

  it('shows pools that run or wait at once and folds the ones with nothing to do', () => {
    const view = poolView([
      pool('pool:idle-a', { max_slots: 4, active: 0, available: 4, queue_length: 0 }),
      pool('pool:busy', { max_slots: 4, active: 1, available: 3, queue_length: 0 }),
      pool('pool:unread', null),
      pool('pool:waiting', { max_slots: 2, active: 0, available: 2, queue_length: 1 }),
      pool('pool:idle-b', { max_slots: 1, active: 0, available: 1, queue_length: 0 }),
    ])
    // An unread pool is not idle: its counts are unknown, so it stays in view.
    expect(view.busy.map((r) => r.pool)).toEqual(['pool:waiting', 'pool:busy', 'pool:unread'])
    expect(view.idle.map((r) => r.pool)).toEqual(['pool:idle-a', 'pool:idle-b'])
    expect(view.busy.length + view.idle.length).toBe(view.rows.length)
  })
})
