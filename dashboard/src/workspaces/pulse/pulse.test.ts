import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { html } from '../../lib/html'
import { render, act, fireEvent, waitFor, cleanup } from '@testing-library/react'
import {
  formatObserved,
  observedAbsent,
  observedFailed,
  observedValue,
  resourceCache,
} from '../../core/resource-cache'
import { resetTimeWindowForTests } from '../../core/time-window'
import * as observer from '../../core/observer'
import { resetObserverStateForTests } from '../../core/observer'
import { resetAuthStateForTests, authSession } from '../../core/auth'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import {
  isKeeperToolApprovalsRead,
  keeperToolApprovalsData,
  type KeeperToolApprovalWaitFields,
} from '../../test-support/keeper-tool-approvals'
import {
  buildAttentionQueue,
  buildCompanyFleetGroups,
  buildPulseKpis,
  buildTeamHandoffPulse,
  classifySpendStatus,
  failingStreakLabel,
  formatCompactCount,
  formatMilliCandle,
  formatRelativeAge,
  observeKeeperContextPct,
} from './pulse-model'
import { decodePulseKeepers, loadPulseBundle, readPulseBundle } from './pulse-data'
import {
  hitlLoading,
  hitlSourceStatus,
  pendingGateApprovals,
  pendingGoalConfirmations,
  pendingVerifications,
  resetShellStateForTests,
  type HitlSourceStatusMap,
} from '../../shell/shell-state'
import type { ReviewObservation } from '../../lib/review-observation'
import { buildPulseRuntimeUsage } from './pulse-runtime-usage'
import { PulseWorkspace } from './index'
import { REFRESH_BUSY_LABEL, REFRESH_MIN_BUSY_MS } from '../../components/primitives/refresh-button'
import type { PulseKeeperRow } from './types'
import type { ProviderUsageScope, RuntimeAccountsPayload, RuntimeResolvedPayload } from '../runtime/types'
import { standingOf, UNVERIFIED } from '../runtime/runtime-standing.test-fixture'

function makeKeeper(overrides: Partial<PulseKeeperRow> = {}): PulseKeeperRow {
  return {
    name: 'code-reviewer-sister',
    status: 'running',
    phase: 'idle',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    runtime_id: 'claude-code',
    sandbox_profile: 'microvm',
    context_ratio: 0.42,
    context_tokens: 84_000,
    context_max: 200_000,
    context_unavailable_reason: null,
    next_action: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    recent_turns: null,
    candle_balance_milli: '5000',
    directory_issue: null,
    ...overrides,
  }
}

const USAGE_NOW = 1_700_000_000

/** The words a server 403 carries; a view that shows the failed read shows them. */
const ACCOUNTS_REFUSAL = 'operator accounts refused for this session'

const EMPTY_RESOLVED: RuntimeResolvedPayload = {
  config_path: 'runtime.toml',
  default_route: 'default',
  default_runtime: null,
  runtimes: [],
  lanes: [],
  exact_lanes: { state: 'read', lanes: [] },
  assignments: [],
}

type AccountFields = 'scope_id' | 'credential_source' | 'standing'
type AccountRow = Omit<ProviderUsageScope, AccountFields | 'runtime_ids'>
  & Partial<Pick<ProviderUsageScope, AccountFields>>
  & { readonly runtime_ids: readonly [string, ...string[]] }

/** GET /api/v1/runtime/accounts for accounts the runtime config uses
 *  (build_accounts in server_dashboard_runtime_resolved_json.ml): each lists
 *  at least one runtime. A row a test leaves partial reads as a runtime.toml
 *  provider row. */
function accountsOf(rows: readonly AccountRow[]): RuntimeAccountsPayload {
  return {
    generated_at_iso: '2026-12-03T00:00:00Z',
    source: 'runtime.toml',
    provider_usage_windows_since: USAGE_NOW - 3600,
    provider_usage_windows: rows.map((row) => {
      const providerId = row.providers[0]?.id ?? row.scope
      return {
        scope_id: `scope-${providerId}`,
        credential_source: { kind: 'provider_row', provider: providerId },
        standing: UNVERIFIED,
        ...row,
      }
    }),
  }
}

/** The runtime document that holds every runtime the accounts list, so each
 *  account joins its runtimes. */
function resolvedFor(accounts: RuntimeAccountsPayload): RuntimeResolvedPayload {
  return {
    ...EMPTY_RESOLVED,
    runtimes: accounts.provider_usage_windows.flatMap((scope) => scope.runtime_ids.map((id) => ({
      id,
      provider: scope.providers[0]?.display_name ?? id,
      provider_id: scope.providers[0]?.id ?? id,
      model: 'fixture-model',
      effective_max_context: 200_000,
      max_context_source: 'capability',
      max_output_tokens: null,
      is_local: false,
      is_default: false,
      quota_rest: null,
      standing: UNVERIFIED,
      last_success: null,
    }))),
  }
}

/** The accounts and a runtime document that holds their runtimes. */
function joinedAccounts(rows: readonly AccountRow[]): {
  readonly accounts: RuntimeAccountsPayload
  readonly resolved: RuntimeResolvedPayload
} {
  const accounts = accountsOf(rows)
  return { accounts, resolved: resolvedFor(accounts) }
}

describe('Pulse Workspace — Model & Formatters', () => {
  it('formats compact counts with exact tooltips and preserves zero vs absent', () => {
    expect(formatCompactCount(63_200_000)).toEqual({ short: '63.2M', exact: '63,200,000' })
    expect(formatCompactCount(400_000)).toEqual({ short: '400k', exact: '400,000' })
    expect(formatCompactCount(0)).toEqual({ short: '0', exact: '0' })

    const zeroCtx = observeKeeperContextPct(makeKeeper({ context_ratio: 0 }))
    expect(formatObserved(zeroCtx, (v) => `${v}%`)).toBe('0%')

    const absentCtx = observeKeeperContextPct(makeKeeper({ context_ratio: null, context_unavailable_reason: 'no_turn' }))
    expect(formatObserved(absentCtx, (v) => `${v}%`)).toBe('없음')
  })

  it('classifies $0 Sub, $0 Exhausted, ? Unreported, and reported USD honestly', () => {
    const subZero = classifySpendStatus(
      observedValue([
        { keeper_name: 'k1', total_cost_usd: null, cost_reported_samples: 0, cost_unreported_samples: 12, total_tokens: 1000, sample_count: 12 },
      ]),
      observedValue({
        state: 'available',
        days: 1,
        reported_no_windows: [],
        undecodable_points: 0,
        points: [{ scope_id: 'claude', source: 'sub', kind: 'subscription', limit_id: null, observed_at: USAGE_NOW - 60, resets_at: null, utilization: { unit: 'credit_unlimited' } }],
      }),
      0,
      USAGE_NOW,
    )
    expect(subZero.kind).toBe('subscription_zero')

    const realWindowSub = classifySpendStatus(
      observedValue([
        { keeper_name: 'k1', total_cost_usd: null, cost_reported_samples: 0, cost_unreported_samples: 5, total_tokens: 500, sample_count: 5 },
      ]),
      observedValue({
        state: 'available',
        days: 1,
        reported_no_windows: [],
        undecodable_points: 0,
        points: [
          { scope_id: 'claude', source: 'quota', kind: '5h', limit_id: null, observed_at: USAGE_NOW - 60, resets_at: USAGE_NOW + 3600, utilization: { unit: 'fraction', value: 0.35 } },
          { scope_id: 'codex', source: 'quota', kind: 'weekly', limit_id: null, observed_at: USAGE_NOW - 60, resets_at: USAGE_NOW + 86400, utilization: { unit: 'percent', value: 42 } },
        ],
      }),
      0,
      USAGE_NOW,
    )
    expect(realWindowSub.kind).toBe('subscription_zero')
    if (realWindowSub.kind === 'subscription_zero') {
      expect(realWindowSub.quota.subscription).toBe(2)
    }

    const exhaustedZero = classifySpendStatus(
      observedValue([
        { keeper_name: 'k1', total_cost_usd: null, cost_reported_samples: 0, cost_unreported_samples: 3, total_tokens: 500, sample_count: 3 },
      ]),
      observedValue({
        state: 'available',
        days: 1,
        reported_no_windows: [],
        undecodable_points: 0,
        points: [{ scope_id: 'codex', source: 'quota', kind: 'rate', limit_id: null, observed_at: USAGE_NOW - 60, resets_at: USAGE_NOW + 1800, utilization: { unit: 'fraction', value: 1.0 } }],
      }),
      0,
      USAGE_NOW,
    )
    expect(exhaustedZero.kind).toBe('exhausted_zero')

    const unreported = classifySpendStatus(
      observedAbsent(),
      observedValue({ state: 'unavailable', reason: 'ledger store offline' }),
      null,
      USAGE_NOW,
    )
    expect(unreported.kind).toBe('unreported')

    const reported = classifySpendStatus(
      observedValue([
        { keeper_name: 'k1', total_cost_usd: 14.25, cost_reported_samples: 10, cost_unreported_samples: 0, total_tokens: 400_000, sample_count: 10 },
      ]),
      observedAbsent(),
      null,
      USAGE_NOW,
    )
    expect(reported.kind).toBe('reported')
    if (reported.kind === 'reported') {
      expect(reported.usd).toBeCloseTo(14.25)
    }
  })

  it('builds strictly 4 KPI hero cards with zero orphan 7th card', () => {
    const kpis = buildPulseKpis({
      shell: observedValue({
        generated_at: null,
        project: 'masc',
        version: '0.81.0',
        counts: { agents: 4, tasks: 20, tasks_done_24h: 12, keepers: 3, configured_keepers: 4, total_runtimes: 2 },
        scorecard: {
          tasks_done_24h: 12,
          tasks_awaiting_verification: 3,
          tasks_in_progress: 2,
          unanswered_rejections: null,
          oldest_unanswered_rejection_at: null,
          turns_24h: 400_000,
          cost_24h_usd: 0,
          verifications_passed_24h: 10,
          verifications_rejected_24h: 1,
          goals_completed_24h: 1,
        },
        groups: [],
      }),
      keepers: observedValue([makeKeeper(), makeKeeper({ name: 'e-masc-the-leader', health: 'failing' })]),
      costs: observedValue([
        { keeper_name: 'code-reviewer-sister', total_cost_usd: null, cost_reported_samples: 0, cost_unreported_samples: 5, total_tokens: 63_200_000, sample_count: 5 },
      ]),
      usage: observedValue({
        state: 'available',
        days: 1,
        reported_no_windows: [],
        undecodable_points: 0,
        points: [{ scope_id: 'claude', source: 'sub', kind: 'subscription', limit_id: null, observed_at: USAGE_NOW - 60, resets_at: null, utilization: { unit: 'credit_unlimited' } }],
      }),
      window: '24h',
      nowSec: USAGE_NOW,
    })

    expect(kpis).toHaveLength(4)
    expect(kpis.map((k) => k.id)).toEqual(['active_keepers', 'tasks_24h', 'turns_24h', 'spend_24h'])
    expect(formatObserved(kpis[2]!.value)).toBe('400k')
    expect(kpis[2]!.secondary).toBe('63.2M tokens')
    expect(formatObserved(kpis[3]!.value)).toBe('$0 Sub')
  })

  it('keeps unknown task totals unknown when only the other task metric is reported', () => {
    const makeShell = (done: number | null, awaiting: number | null) => observedValue({
      generated_at: null,
      project: null,
      version: null,
      counts: { agents: null, tasks: null, tasks_done_24h: done, keepers: null, configured_keepers: null, total_runtimes: null },
      scorecard: {
        tasks_done_24h: done,
        tasks_awaiting_verification: awaiting,
        tasks_in_progress: null,
        unanswered_rejections: null,
        oldest_unanswered_rejection_at: null,
        turns_24h: null,
        cost_24h_usd: null,
        verifications_passed_24h: null,
        verifications_rejected_24h: null,
        goals_completed_24h: null,
      },
      groups: [],
    })
    const makeKpis = (done: number | null, awaiting: number | null) => buildPulseKpis({
      shell: makeShell(done, awaiting),
      keepers: observedAbsent(),
      costs: observedAbsent(),
      usage: observedAbsent(),
      window: '24h',
      nowSec: USAGE_NOW,
    })

    const doneUnknown = makeKpis(null, 3).find((kpi) => kpi.id === 'tasks_24h')!
    expect(formatObserved(doneUnknown.value)).toBe('미보고')
    expect(doneUnknown.secondary).toBe('검증 대기 3')
    expect(doneUnknown.exactTooltip).toBe('검증 대기 3건')

    const awaitingUnknown = makeKpis(4, null).find((kpi) => kpi.id === 'tasks_24h')!
    expect(formatObserved(awaitingUnknown.value)).toBe('4')
    expect(awaitingUnknown.secondary).toBe('검증 대기 미확인')
    expect(awaitingUnknown.exactTooltip).toBe('24h 완료 4건')
  })

  it('sorts attention queue by severity and maps routes accurately', () => {
    const now = 1_700_000_000
    const queue = buildAttentionQueue({
      approvals: [{ approval_id: 'a1', keeper: 'code-reviewer-sister', tool_call_id: 'tc1', tool: 'bash', question: 'Run test?', because: null, asked_at: now - 30, timeout_sec: null }],
      asks: [{ ask_id: 'ask1', keeper: 'e-masc-the-leader', summary: 'Choose release tag', created_at: now - 120, question_count: 1 }],
      keepers: [makeKeeper({
        name: 'broken-keeper',
        health: 'failing',
        attention: { state: 'blocked', summary: 'provider 429' },
        runtime_blocker_summary: 'provider 429',
      })],
    })

    expect(queue).toHaveLength(3)
    expect(queue[0]!.severity).toBe('critical')
    expect(queue.find((q) => q.kind === 'approval')?.route).toBe('/work/inbox')
    expect(queue.find((q) => q.kind === 'keeper_failure')?.route).toBe('/keepers/broken-keeper/chat')
  })

  it('lists, within a severity, the row that began earliest first and a row with no time last', () => {
    const now = 1_700_000_000
    const approval = (id: string, askedAt: number | null) => ({
      approval_id: id, keeper: 'sample-keeper', tool_call_id: `tc-${id}`, tool: 'bash', question: 'Run?', because: null, asked_at: askedAt, timeout_sec: null,
    })
    const queue = buildAttentionQueue({
      approvals: [approval('untimed', null), approval('recent', now - 5), approval('oldest', now - 900), approval('middle', now - 60)],
      asks: [{ ask_id: 'older-than-all', keeper: 'sample-keeper', summary: 'Choose', created_at: now - 9_000, question_count: 1 }],
      keepers: [],
    })
    expect(queue.map((item) => item.id)).toEqual([
      'approval:oldest',
      'approval:middle',
      'approval:recent',
      'approval:untimed',
      'ask:older-than-all',
    ])
    expect(queue.map((item) => item.sinceSec)).toEqual([now - 900, now - 60, now - 5, null, now - 9_000])
  })

  it('groups fleet keepers by company and anchors 24h sparklines with null gaps before known_since', () => {
    const now = 1_700_000_000
    const slotTs = Math.floor(now / 1800) * 1800
    const groups = buildCompanyFleetGroups({
      keepers: [
        makeKeeper({
          name: 'code-reviewer-sister',
          recent_turns: {
            known_since: slotTs - 3600,
            slots: [{ starts_at: slotTs, ok: 4, rested: 1, failed: 0, scheduled: 2, reacted: 1, chat: 2, own: 0, unknown: 0 }],
          },
        }),
        makeKeeper({ name: 'code-reviewer-uncle' }),
      ],
      shellGroups: [{ group: 'Reviewers', keeper_count: 2, keepers: ['code-reviewer-sister', 'code-reviewer-uncle'] }],
      window: '7d',
      nowSec: now,
    })

    expect(groups).toHaveLength(1)
    expect(groups[0]!.group).toBe('Reviewers')
    expect(groups[0]!.window).toBe('24h')
    expect(groups[0]!.turnsInWindow).toBe(5)
    expect(groups[0]!.sparklineData[0]).toHaveLength(48)
    // Prior unobserved slots before known_since must be null (gap), NEVER fabricated 0
    expect(groups[0]!.sparklineData[1]![0]).toBeNull()
    expect(groups[0]!.sparklineData[1]![47]).toBe(5)
  })

  it('keeps named, unassigned, and unobserved group identities separate', () => {
    const groups = buildCompanyFleetGroups({
      keepers: [
        makeKeeper({ name: 'general-keeper' }),
        makeKeeper({ name: 'unassigned-keeper' }),
        makeKeeper({ name: 'unobserved-keeper' }),
      ],
      shellGroups: [
        { group: 'General', keeper_count: 1, keepers: ['general-keeper'] },
        { group: null, keeper_count: 1, keepers: ['unassigned-keeper'] },
      ],
      window: '24h',
      nowSec: USAGE_NOW,
    })
    expect(groups.map((group) => [group.group, group.keepers[0]?.name])).toEqual([
      ['General', 'general-keeper'],
      [null, 'unassigned-keeper'],
      [undefined, 'unobserved-keeper'],
    ])
  })

  it('keeps Turns/Spend KPIs honestly labeled 24h even when global timeWindow is 7d/30d', () => {
    const kpis = buildPulseKpis({
      shell: observedValue({
        generated_at: null,
        project: 'masc',
        version: '0.81.0',
        counts: { agents: 1, tasks: 1, tasks_done_24h: 1, keepers: 1, configured_keepers: 1, total_runtimes: 1 },
        scorecard: {
          tasks_done_24h: 1,
          tasks_awaiting_verification: 0,
          tasks_in_progress: 0,
          unanswered_rejections: null,
          oldest_unanswered_rejection_at: null,
          turns_24h: 10,
          cost_24h_usd: 1.5,
          verifications_passed_24h: 1,
          verifications_rejected_24h: 0,
          goals_completed_24h: 0,
        },
        groups: [],
      }),
      keepers: observedValue([makeKeeper()]),
      costs: observedAbsent(),
      usage: observedAbsent(),
      window: '30d',
      nowSec: USAGE_NOW,
    })
    expect(kpis[2]!.label).toBe('Turns / 24h')
    expect(kpis[3]!.label).toBe('Spend / 24h')
    expect(kpis[3]!.secondary).toContain('비용 24h')
  })

  it('says on the Spend and Turns KPIs that the Keeper costs refresh failed while keeping the last figures', () => {
    const shell = observedValue({
      generated_at: null,
      project: 'masc',
      version: '0.81.0',
      counts: { agents: 1, tasks: 1, tasks_done_24h: 1, keepers: 1, configured_keepers: 1, total_runtimes: 1 },
      scorecard: {
        tasks_done_24h: 1,
        tasks_awaiting_verification: 0,
        tasks_in_progress: 0,
        unanswered_rejections: null,
        oldest_unanswered_rejection_at: null,
        turns_24h: 10,
        cost_24h_usd: null,
        verifications_passed_24h: 1,
        verifications_rejected_24h: 0,
        goals_completed_24h: 0,
      },
      groups: [],
    })
    const rows = [
      { keeper_name: 'k1', total_cost_usd: 14.25, cost_reported_samples: 10, cost_unreported_samples: 0, total_tokens: 400_000, sample_count: 10 },
    ]
    const refreshError = {
      kind: 'server' as const,
      status: 504,
      code: null,
      message: 'costs computation timed out',
      retryable: true,
    }
    type KpiInput = Parameters<typeof buildPulseKpis>[0]
    const build = (costs: KpiInput['costs'], usage: KpiInput['usage'] = observedAbsent()) => {
      const kpis = buildPulseKpis({
        shell,
        keepers: observedValue([makeKeeper()]),
        costs,
        usage,
        window: '24h',
        nowSec: USAGE_NOW,
      })
      return { turns: kpis[2]!, spend: kpis[3]! }
    }

    const fresh = build(observedValue(rows))
    expect(fresh.spend.secondary).not.toContain('갱신 실패')
    expect(fresh.spend.tone).toBe('default')
    expect(fresh.turns.secondary).toContain('tokens')
    expect(fresh.turns.secondary).not.toContain('갱신 실패')

    const retained = build({ kind: 'value', data: rows, stale: true, updatedAt: 0, refreshError })
    expect(retained.spend.value).toMatchObject({ kind: 'value', data: '$14.25' })
    expect(retained.spend.secondary).toContain('마지막 조회 · 갱신 실패')
    expect(retained.spend.exactTooltip).toContain('costs computation timed out')
    expect(retained.spend.exactTooltip).toContain(fresh.spend.exactTooltip!)
    expect(retained.spend.tone).toBe('warn')
    // The turn count does not come from the costs answer. Each build stamps its
    // own `updatedAt` on the value, so compare what the card shows.
    expect(retained.turns.value).toMatchObject({ kind: 'value', data: '10' })
    // The token sum on the Turns card comes from the same retained answer.
    expect(retained.turns.secondary).toContain(fresh.turns.secondary!)
    expect(retained.turns.secondary).toContain('마지막 조회 · 갱신 실패')
    expect(retained.turns.exactTooltip).toContain('마지막 조회 · 갱신 실패')
    // Rows that carry no token count came from the retained answer too.
    const retainedNoTokens = build({
      kind: 'value',
      data: rows.map((row) => ({ ...row, total_tokens: null })),
      stale: true,
      updatedAt: 0,
      refreshError,
    })
    expect(retainedNoTokens.turns.secondary).toBe('토큰 미보고 (마지막 조회 · 갱신 실패)')

    // A first read that failed is a failure on both cards, not unreported spend or tokens.
    const failed = build(observedFailed(refreshError))
    expect(failed.spend.value).toMatchObject({ kind: 'failed' })
    expect(failed.spend.secondary).toContain('조회 실패')
    expect(failed.spend.tone).toBe('bad')
    expect(failed.turns.secondary).toBe('토큰 조회 실패')
    // The reason the usage read gave stays on the failed card beside the costs error.
    const failedNoUsage = build(
      observedFailed(refreshError),
      observedValue({ state: 'unavailable', reason: 'ledger store offline' }),
    )
    expect(failedNoUsage.spend.value).toMatchObject({ kind: 'failed' })
    expect(failedNoUsage.spend.exactTooltip).toContain('costs computation timed out')
    expect(failedNoUsage.spend.exactTooltip).toContain('ledger store offline')
  })

  it('extracts multi-keeper team handoff & succession entries without Cytoscape', () => {
    const handoffs = buildTeamHandoffPulse(
      [
        {
          id: 'p1',
          title: 'PR #123 handoff',
          body: 'Passing review to @code-reviewer-uncle',
          author: 'code-reviewer-sister',
          hearth: 'pr-review',
          created_at: '2026-11-24T00:00:00Z',
          reply_count: 2,
          mentions: [],
          succession_parent_id: null,
        },
        {
          id: 'p2',
          title: 'Leader succession',
          body: 'Continuing sprint',
          author: 'e-masc-the-leader',
          hearth: 'ops',
          created_at: '2026-11-24T00:01:00Z',
          reply_count: 0,
          mentions: [],
          succession_parent_id: 'p0',
        },
      ],
      [makeKeeper({ name: 'code-reviewer-sister' }), makeKeeper({ name: 'code-reviewer-uncle' }), makeKeeper({ name: 'e-masc-the-leader' })],
    )

    expect(handoffs).toHaveLength(2)
    expect(handoffs[0]!.kind).toBe('handoff')
    expect(handoffs[0]!.toKeepers).toEqual(['code-reviewer-uncle'])
    expect(handoffs[0]!.route).toBe('/knowledge/board/p1')
    expect(handoffs[1]!.kind).toBe('succession')
    expect(handoffs[1]!.route).toBe('/knowledge/board/p2')
  })

  it('surfaces path-resting keepers, failover details, and ok/rested/failed breakdown on Pulse', () => {
    const now = 1_700_000_000
    const slotTs = Math.floor(now / 1800) * 1800
    const restingKeeper = makeKeeper({
      name: 'resting-keeper',
      health: 'healthy',
      keepalive_running: true,
      paused: false,
      runtime_path_rest: { status: 'resting', runtime_id: 'ollama_cloud', release_at: '2026-11-25T02:00:00Z', release_basis: 'rate_limit' },
      recent_turns: {
        known_since: slotTs - 3600,
        slots: [{ starts_at: slotTs, ok: 1, rested: 3, failed: 5, scheduled: 0, reacted: 0, chat: 0, own: 0, unknown: 0 }],
      },
    })
    const pausedOnRestingRuntime = makeKeeper({
      name: 'paused-keeper',
      health: 'healthy',
      phase: 'paused',
      keepalive_running: false,
      paused: true,
      runtime_path_rest: { status: 'resting', runtime_id: 'ollama_cloud', release_at: '2026-11-25T02:00:00Z', release_basis: 'rate_limit' },
    })
    const failingKeeper = makeKeeper({
      name: 'failing-keeper',
      health: 'failing',
      attention: { state: 'retrying' },
      operator_disposition: 'retry_later',
      failing_since: now - 180,
      runtime_lane_failures: [
        { runtime_id: 'ollama_cloud', summary: 'session limit', fault_kind: 'rate_limit' },
      ],
    })
    const queue = buildAttentionQueue({
      approvals: [],
      asks: [],
      keepers: [restingKeeper, pausedOnRestingRuntime, failingKeeper],
    })
    expect(queue).toHaveLength(1)
    expect(queue.some((q) => q.keeper === 'paused-keeper')).toBe(false)
    expect(queue.find((q) => q.keeper === 'resting-keeper')?.title).toContain('경로 휴식')

    const groups = buildCompanyFleetGroups({
      keepers: [restingKeeper, pausedOnRestingRuntime, failingKeeper],
      shellGroups: [],
      window: '24h',
      nowSec: now,
    })
    const restGroup = groups.find((g) => g.keepers.some((k) => k.name === 'resting-keeper'))!
    expect(restGroup.activeCount).toBe(1)
    expect(restGroup.restingCount).toBe(1)
    expect(restGroup.okTurnsInWindow).toBe(1)
    expect(restGroup.restedTurnsInWindow).toBe(3)
    expect(restGroup.failedTurnsInWindow).toBe(5)
  })

  it('says how many turns in a row a failing Keeper has failed, ahead of the cause', () => {
    const now = 1_780_000_000
    const failing = makeKeeper({
      name: 'failing-keeper',
      health: 'failing',
      failing_since: now - 180,
      turn_failure_streak: { count: 3, since: now - 180 },
      attention: { state: 'blocked', summary: 'Runtime attempts exhausted' },
      runtime_blocker_summary: 'Runtime attempts exhausted',
      operator_disposition: 'retry_later',
    })
    const [row] = buildAttentionQueue({ approvals: [], asks: [], keepers: [failing] })
    expect(row?.detail).toBe('연속 실패 3회 · Runtime attempts exhausted · 조치: retry_later')
    expect(row?.sinceSec).toBe(now - 180)

    const noStreak = makeKeeper({
      name: 'failing-keeper',
      health: 'failing',
      failing_since: now - 180,
      attention: { state: 'blocked', summary: 'Runtime attempts exhausted' },
      runtime_blocker_summary: 'Runtime attempts exhausted',
    })
    const [plain] = buildAttentionQueue({ approvals: [], asks: [], keepers: [noStreak] })
    expect(plain?.detail).toBe('Runtime attempts exhausted')
  })

  it('says the start is not known for a streak the server restored after a restart', () => {
    const now = 1_780_000_000
    // The row the server sends right after a restart: the durable store kept
    // the count and not the start, and the latched reason is the count itself,
    // so the blocker summary names it too.
    const restored = makeKeeper({
      name: 'failing-keeper',
      health: 'failing',
      failing_since: null,
      turn_failure_streak: { count: 63, since: null },
      attention: { state: 'retrying' },
      runtime_blocker_summary: 'Keeper turn failed 63 consecutive cycle(s); no execution receipt names the cause',
      last_failure: { cause: 'turn', at_unix: now - 420 },
    })
    expect(failingStreakLabel(restored)).toBe('연속 실패 63회 (시작 시각 모름)')

    // A heartbeat failure gives the row a start. It is not the streak's.
    const restoredWithHeartbeatFailure = makeKeeper({
      name: 'failing-keeper',
      health: 'failing',
      failing_since: now - 60,
      turn_failure_streak: { count: 63, since: null },
    })
    expect(failingStreakLabel(restoredWithHeartbeatFailure)).toBe('연속 실패 63회 (시작 시각 모름)')

    expect(failingStreakLabel({ turn_failure_streak: { count: 1, since: now - 60 } })).toBe('연속 실패 1회')
    expect(failingStreakLabel({ turn_failure_streak: null })).toBeNull()
    expect(failingStreakLabel({})).toBeNull()
  })

  it('reads the run of failed turns as a whole count above zero with a start or null, or as no streak', () => {
    const decoded = (value: unknown) =>
      decodePulseKeepers({ keepers: [{ name: 'k', turn_failure_streak: value }] })[0]?.turn_failure_streak
    expect(decoded({ count: 63, since: null })).toEqual({ count: 63, since: null })
    expect(decoded({ count: 1, since: 1_780_000_000 })).toEqual({ count: 1, since: 1_780_000_000 })
    expect(decoded({ count: 2 })).toEqual({ count: 2, since: null })
    for (const notAStreak of [
      { count: 0, since: 1 }, { count: -2 }, { count: 2.5 }, { count: '3' }, { since: 1 },
      // A start of the wrong shape is not "the server does not know the start".
      { count: 2, since: '1780000000' }, { count: 2, since: true }, { count: 2, since: Number.NaN },
      63, null, undefined, [], 'streak',
    ]) {
      expect(decoded(notAStreak)).toBeNull()
    }
  })

  it('formats decimal-string milli-Candle values without float precision loss', () => {
    expect(formatObserved(formatMilliCandle('1234567890123'))).toBe('1,234,567,890.123')
    expect(formatObserved(formatMilliCandle('0'))).toBe('0.000')
    expect(formatObserved(formatMilliCandle(null))).toBe('없음')
  })

  it('projects usable runtime balances and subscriptions for Pulse while hiding unusable scopes', () => {
    const summary = buildPulseRuntimeUsage({
      ...joinedAccounts([
        {
          scope: 'provider:deepseek',
          runtime_ids: ['deepseek.chat'],
          credential_state: 'configured',
          providers: [{ id: 'deepseek', display_name: 'DeepSeek' }],
          state: 'reported',
          windows: [
            {
              limit_id: 'CNY',
              window: { kind: 'provider_label', label: 'account credit balance' },
              utilization: { unit: 'credit_balance', currency: 'CNY', total: null, remaining: 50 },
              resets_at: null,
              observed_at: USAGE_NOW - 30,
              source: 'deepseek.balance',
              role: 'gates_model_calls',
            },
            {
              limit_id: 'USD',
              window: { kind: 'provider_label', label: 'account credit balance' },
              utilization: { unit: 'credit_balance', currency: 'USD', total: null, remaining: 0 },
              resets_at: null,
              observed_at: USAGE_NOW - 30,
              source: 'deepseek.balance',
              role: 'gates_model_calls',
            },
          ],
        },
        {
          scope: 'provider:claude',
          runtime_ids: ['claude.sonnet'],
          credential_state: 'client_managed',
          providers: [{ id: 'claude', display_name: 'Claude' }],
          state: 'reported',
          windows: [
            {
              limit_id: null,
              window: { kind: 'five_hour' },
              utilization: { unit: 'fraction', value: 0.3 },
              resets_at: USAGE_NOW + 3600,
              observed_at: USAGE_NOW - 30,
              source: 'claude_code.rate_limit_event',
              role: 'gates_model_calls',
            },
          ],
        },
        {
          scope: 'provider:xai',
          runtime_ids: ['xai.grok'],
          credential_state: 'missing',
          standing: standingOf('blocked_account', 'key_missing'),
          providers: [{ id: 'xai', display_name: 'xAI' }],
          state: 'not_reported_since_start',
          windows: [],
        },
      ]),
      metrics24h: null,
      nowSec: USAGE_NOW,
    })

    expect(summary.usableCount).toBe(2)
    expect(summary.hiddenUnusableCount).toBe(1)
    expect(summary.creditTotals).toEqual(['CNY 50.00'])
    expect(summary.items.map((i) => [i.providerId, i.primaryBadge])).toEqual([
      ['deepseek', 'CNY 50.00'],
      ['claude', '30% 사용'],
    ])
  })

  it('handles credit_unlimited, stale reset windows, highest active gating window, and multi-currency parity on Pulse', () => {
    const summary = buildPulseRuntimeUsage({
      ...joinedAccounts([
        // Codex: 5h 100% + credit_unlimited -> '무제한 크레딧' (no red 100% bar)
        {
          scope: 'provider:codex',
          runtime_ids: ['codex.gpt'],
          credential_state: 'client_managed',
          providers: [{ id: 'codex', display_name: 'Codex' }],
          state: 'reported',
          windows: [
            {
              limit_id: null,
              window: { kind: 'five_hour' },
              utilization: { unit: 'percent', value: 100 },
              resets_at: USAGE_NOW + 3600,
              observed_at: USAGE_NOW - 30,
              source: 'codex.account_rate_limits_read',
              role: 'gates_model_calls',
            },
            {
              limit_id: 'codex',
              window: { kind: 'provider_label', label: 'credit balance' },
              utilization: { unit: 'credit_unlimited' },
              resets_at: null,
              observed_at: USAGE_NOW - 30,
              source: 'codex.account_rate_limits_read',
              role: 'counts_other_use',
            },
          ],
        },
        // DeepSeek: [CNY 50, USD 10] -> primary USD ($10.00), detail includes CNY 50.00
        {
          scope: 'provider:deepseek',
          runtime_ids: ['deepseek.chat'],
          credential_state: 'configured',
          providers: [{ id: 'deepseek', display_name: 'DeepSeek' }],
          state: 'reported',
          windows: [
            {
              limit_id: 'CNY',
              window: { kind: 'provider_label', label: 'account credit balance' },
              utilization: { unit: 'credit_balance', currency: 'CNY', total: null, remaining: 50 },
              resets_at: null,
              observed_at: USAGE_NOW - 30,
              source: 'deepseek.balance',
              role: 'gates_model_calls',
            },
            {
              limit_id: 'USD',
              window: { kind: 'provider_label', label: 'account credit balance' },
              utilization: { unit: 'credit_balance', currency: 'USD', total: null, remaining: 10 },
              resets_at: null,
              observed_at: USAGE_NOW - 30,
              source: 'deepseek.balance',
              role: 'gates_model_calls',
            },
          ],
        },
        // Stale elapsed 5h 100% + active 7d 40% + aux counts_other_use 100% -> 40% 사용 & '7d 40%'
        {
          scope: 'provider:zai',
          runtime_ids: ['zai.glm'],
          credential_state: 'configured',
          providers: [{ id: 'zai', display_name: 'Z.AI' }],
          state: 'reported',
          windows: [
            {
              limit_id: '5h',
              window: { kind: 'five_hour' },
              utilization: { unit: 'percent', value: 100 },
              resets_at: USAGE_NOW - 60,
              observed_at: USAGE_NOW - 600,
              source: 'zai.quota_limit',
              role: 'gates_model_calls',
            },
            {
              limit_id: '7d',
              window: { kind: 'seven_day' },
              utilization: { unit: 'percent', value: 40 },
              resets_at: USAGE_NOW + 86_400,
              observed_at: USAGE_NOW - 30,
              source: 'zai.quota_limit',
              role: 'gates_model_calls',
            },
            {
              limit_id: 'time',
              window: { kind: 'provider_label', label: 'TIME_LIMIT' },
              utilization: { unit: 'percent', value: 100 },
              resets_at: null,
              observed_at: USAGE_NOW - 30,
              source: 'zai.quota_limit',
              role: 'counts_other_use',
            },
          ],
        },
      ]),
      metrics24h: null,
      nowSec: USAGE_NOW,
    })

    const byId = new Map(summary.items.map((i) => [i.providerId, i]))
    expect(byId.get('codex')?.primaryBadge).toBe('무제한 크레딧')
    expect(byId.get('codex')?.usagePct).toBeNull()
    expect(byId.get('codex')?.tone).toBe('ok')
    expect(byId.get('deepseek')?.primaryBadge).toBe('$10.00')
    expect(byId.get('deepseek')?.detailText).toContain('CNY 50.00')
    expect(byId.get('zai')?.primaryBadge).toBe('40% 사용')
    expect(byId.get('zai')?.usagePct).toBe(40)
    expect(byId.get('zai')?.barTone).toBe('ok')
    expect(byId.get('zai')?.detailText).toContain('7d 40%')
    expect(byId.get('zai')?.detailText).not.toContain('5h 100%')
  })

  it('uses zero raw hex colors and zero off-grid px spacing literals in pulse.css', () => {
    const cssPath = resolve(process.cwd(), 'src/workspaces/pulse/pulse.css')
    const css = readFileSync(cssPath, 'utf8')
    expect(css).not.toMatch(/#[0-9a-fA-F]{3,8}\b/)
    expect(css).not.toMatch(/\b(?:padding|margin|gap):\s*[^;]*\b(?:1|2|3|5|6|10)px\b/)
  })
})

// The shell's own poll has read its queues, as it has in the running app
// before Pulse is looked at. These tests do not start that poll.
const SHELL_SOURCES_READ: HitlSourceStatusMap = {
  approvals: { kind: 'ok' },
  asks: { kind: 'ok' },
  gate: { kind: 'ok' },
  planning: { kind: 'ok' },
  verification: { kind: 'ok' },
}

describe('PulseWorkspace DOM Integration', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetTimeWindowForTests('24h')
    resetObserverStateForTests()
    resetShellStateForTests()
    hitlSourceStatus.value = SHELL_SOURCES_READ
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    resetShellStateForTests()
  })

  it('renders 4-KPI Hero Strip, Attention Queue, Fleet Groups, and navigates on click with <1200 DOM nodes', async () => {
    let releaseUsage!: () => void
    const waitForUsage = new Promise<void>((resolve) => { releaseUsage = resolve })
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/api/v1/dashboard/shell')) {
        return json({
          counts: { keepers: 2, configured_keepers: 2, tasks_done_24h: 9 },
          scorecard_24h: { tasks_done_24h: 9, tasks_awaiting_verification: 2, turns_24h: 1250, cost_24h_usd: 0 },
          groups: [{ group: 'Core', keeper_count: 2, keepers: ['code-reviewer-sister', 'e-masc-the-leader'] }],
        })
      }
      if (url.includes('/api/v1/gate/keepers')) {
        return json({
          keepers: [
            { name: 'code-reviewer-sister', status: 'running', phase: 'idle', health: 'healthy', attention: { state: 'clear' }, paused: false, keepalive_running: true, runtime_id: 'claude-code', context_ratio: 0.35 },
            { name: 'e-masc-the-leader', status: 'running', phase: 'idle', health: 'failing', attention: { state: 'retrying' }, paused: false, keepalive_running: true, runtime_id: 'codex', context_ratio: 0.78, runtime_blocker_summary: 'rate limited' },
          ],
        })
      }
      if (url.includes('/api/v1/dashboard/keeper-costs')) {
        return json({ keepers: [{ keeper_name: 'code-reviewer-sister', total_cost_usd: null, cost_reported_samples: 0, cost_unreported_samples: 8, total_tokens: 400_000, sample_count: 8 }] })
      }
      if (url.includes('/api/v1/dashboard/provider-usage-history')) {
        await waitForUsage
        return json({ days: 1, reported_no_windows: [], points: [{ scope_id: 'claude', source: 'sub', kind: 'subscription', observed_at: Date.now() / 1000 - 60, resets_at: null, unit: 'credit_unlimited' }] })
      }
      if (url.includes('/api/v1/runtime/resolved')) {
        // The runtimes the accounts below list.
        return json(resolvedFor(accountsOf([
          { scope: 'provider:openrouter', runtime_ids: ['openrouter.claude'], credential_state: 'configured', providers: [{ id: 'openrouter', display_name: 'OpenRouter' }], state: 'not_reported_since_start', windows: [] },
          { scope: 'provider:openai', runtime_ids: ['openai.gpt-5'], credential_state: 'configured', providers: [{ id: 'openai', display_name: 'OpenAI' }], state: 'not_reported_since_start', windows: [] },
          { scope: 'provider:xai', runtime_ids: ['xai.grok'], credential_state: 'missing', providers: [{ id: 'xai', display_name: 'xAI' }], state: 'not_reported_since_start', windows: [] },
        ])))
      }
      if (url.includes('/api/v1/runtime/accounts')) {
        const now = Math.floor(Date.now() / 1000)
        return json({
          generated_at_iso: '2026-12-03T00:00:00Z',
          source: 'runtime.toml',
          provider_usage_windows_since: now - 3600,
          provider_usage_windows: [
            {
              scope: 'provider:openrouter',
              credential_source: { kind: 'env', name: 'OPENROUTER_API_KEY' },
              runtime_ids: ['openrouter.claude'] as const,
              scope_id: 'scope-openrouter',
              credential_state: 'configured',
              providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
              standing: UNVERIFIED,
              state: 'reported',
              windows: [{
                limit_id: null,
                window: { kind: 'provider_label', label: 'account credit balance' },
                utilization: { unit: 'credit_balance', currency: 'USD', total: 100, remaining: 74.75 },
                resets_at: null,
                observed_at: now - 30,
                source: 'openrouter.credits',
                role: 'counts_other_use',
              }],
            },
            {
              scope: 'provider:openai',
              scope_id: 'scope-openai',
              credential_source: { kind: 'provider_row', provider: 'openai' },
              runtime_ids: ['openai.gpt-5'],
              credential_state: 'configured',
              providers: [{ id: 'openai', display_name: 'OpenAI' }],
              standing: UNVERIFIED,
              state: 'not_reported_since_start',
              windows: [],
            },
            {
              scope: 'provider:xai',
              scope_id: 'scope-xai',
              credential_source: { kind: 'env', name: 'XAI_API_KEY' },
              runtime_ids: ['xai.grok'],
              credential_state: 'missing',
              providers: [{ id: 'xai', display_name: 'xAI' }],
              standing: standingOf('blocked_account', 'key_missing'),
              state: 'not_reported_since_start',
              windows: [],
            },
          ],
        })
      }
      if (url.includes('/api/v1/runtime/metrics')) {
        return json({
          history: {
            state: 'ready',
            window_minutes: 1440,
            observed_at: Math.floor(Date.now() / 1000),
            attributed_entries: 12,
            unattributed_entries: 0,
            runtimes: [
              {
                runtime_id: 'openai.gpt-5',
                entry_count: 12,
                success_count: 12,
                error_count: 0,
                total_tool_calls: 3,
                total_input_tokens: 10_000,
                total_output_tokens: 2_000,
                total_cache_read_tokens: null,
                total_cost_usd: 1.45,
                p50_latency_ms: 800,
                p95_latency_ms: 1500,
              },
            ],
          },
        })
      }
      if (isKeeperToolApprovalsRead(url)) {
        return json({
          data: keeperToolApprovalsData([{
            approvalId: 'ap-1', keeper: 'code-reviewer-sister', toolCallId: 'tc-1', tool: 'git_push',
            question: 'Allow push?', askedAt: Date.now() / 1000 - 15,
          }]),
        })
      }
      if (url.includes('/api/v1/keepers/asks')) return json({ asks: [] })
      if (url.startsWith('/graphql')) {
        return json({
          data: {
            goals: {
              __typename: 'GoalsSnapshot',
              pendingApprovalsTotal: 0,
              goals: [{
                id: 'R29hbDpnLTE=',
                goalId: 'g-1',
                title: 'Ship Proposal A+',
                phase: { kind: 'VERIFYING' },
                updatedAt: '2026-12-07T00:00:00Z',
                linkedTaskSummary: { total: 5, done: 4, awaitingVerification: 1 },
                pendingApprovalCount: 0,
                linkedKeeperNames: [],
              }],
            },
          },
        })
      }
      if (url.includes('/api/v1/dashboard/board')) {
        return json({ posts: [{ id: 'b1', title: 'Review handoff', body: 'Over to @e-masc-the-leader', author: 'code-reviewer-sister', comment_count: 2 }] })
      }
      if (url.includes('/api/v1/memory/world')) {
        return json({ schema_version: 1, instance_id: 'i1', generated_at_unix: 1, data: { ledger_state: 'available', inventory: { claims_count: 42, facts_count: 120, conflicts_count: 1 }, briefing: { status: 'ready', text: 'ok' }, world_mvcc: { wiki_count: 14, artifact_count: 7 } } })
      }
      if (url.includes('/api/v1/candle/ledger')) {
        return json({ schema_version: 1, instance_id: 'i1', generated_at_unix: 1, data: { ledger_state: 'missing', total_events: 0, policy: { configuration: 'off', disabled_reason: null, pricing_mode: 'off', half_life: { mode: 'off', half_life_hours: null } }, supply: { issued_milli: '0', burned_milli: '0', circulating_milli: '0', active_keepers: 0 } } })
      }
      return json({})
    })
    vi.stubGlobal('fetch', mockFetch)

    const onNavigate = vi.fn()
    const onInspect = vi.fn()

    const { container, getAllByRole, queryByText } = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${onInspect} />`,
    )

    await waitFor(() => {
      expect(container.querySelectorAll('[data-kpi-id]').length).toBe(4)
      expect(container.textContent).toContain('Ship Proposal A+')
      expect(getAllByRole('button', { name: '이동' }).length).toBeGreaterThan(0)
    })
    expect(container.textContent).not.toContain('$0 Sub')
    fireEvent.click(getAllByRole('button', { name: '이동' })[0]!)
    expect(onNavigate).toHaveBeenCalledWith('/work/inbox')

    releaseUsage()
    await waitFor(() => expect(container.textContent).toContain('$0 Sub'))

    // Zero empty 0.000 Candle box when policy is off; Candle digest is omitted when disabled/empty
    expect(queryByText('0.000 C')).toBeNull()
    const candleDisclosure = container.querySelector<HTMLDetailsElement>('[data-testid="pulse-candle-disclosure"]')
    expect(candleDisclosure).toBeNull()

    // No nested <h2> inside another card heading / no double .pulse-card > .pulse-digest-box wrapper
    expect(container.querySelector('.pulse-card .pulse-digest-box')).toBeNull()
    expect(container.querySelector('h2 h2')).toBeNull()

    // Per-company 92px sparklines start collapsed inside header disclosure button
    const sparkDisclosures = Array.from(container.querySelectorAll<HTMLButtonElement>('[data-testid="pulse-sparkline-disclosure"]'))
    expect(sparkDisclosures.length).toBeGreaterThan(0)
    expect(sparkDisclosures.every((el) => el.getAttribute('aria-expanded') === 'false')).toBe(true)

    // DOM node budget check (<1,200)
    expect(container.querySelectorAll('*').length).toBeLessThan(1200)

    // Available Runtimes · Usage & Balance strip shows usable runtimes and hides missing-key xAI
    await waitFor(() => {
      const rtStrip = container.querySelector<HTMLDetailsElement>('[data-testid="pulse-runtime-usage"]')!
      expect(rtStrip).not.toBeNull()
      expect(rtStrip.open).toBe(false)
      expect(rtStrip.textContent).toContain('OpenRouter')
      expect(rtStrip.textContent).toContain('$74.75 / $100.00')
      expect(rtStrip.textContent).toContain('OpenAI')
      expect(rtStrip.textContent).toContain('잔액 미확인')
      expect(rtStrip.textContent).toContain('호출 12')
      expect(rtStrip.textContent).toContain('$1.45')
      expect(rtStrip.textContent).not.toContain('xAI')
      expect(container.querySelector('[data-testid="pulse-runtime-hidden-count"]')?.textContent).toContain('숨김 1')
    })

    // Zero inline style attributes on Pulse elements (outside uPlot/primitive internals)
    const inlineStyled = Array.from(container.querySelectorAll('[style]')).filter(
      (el) => !el.closest('.uplot-mount'),
    )
    expect(inlineStyled).toHaveLength(0)

  })

  it('keeps Pulse lists visible through retryable refresh failures and replaces them on recovery', async () => {
    let unavailable: 'none' | 'keepers' | 'all' = 'none'
    let revision = 'first'
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const path = String(input)
      const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
        status,
        headers: { 'Content-Type': 'application/json' },
      })
      const fail = () => json({ error: 'source temporarily unavailable' }, 503)
      if (path.includes('/api/v1/gate/keepers')) {
        return unavailable !== 'none' ? fail() : json({
          keepers: [{ name: `keeper-${revision}`, phase: 'idle', health: 'healthy', attention: { state: 'clear' } }],
        })
      }
      if (path.includes('/api/v1/dashboard/board')) {
        return unavailable === 'all' ? fail() : json({
          posts: [{ id: 'b1', title: `Handoff ${revision}`, body: 'Over to @code-reviewer-uncle', author: 'code-reviewer-sister', comment_count: 2 }],
        })
      }
      if (isKeeperToolApprovalsRead(path)) return json({ data: keeperToolApprovalsData() })
      if (path.includes('/api/v1/keepers/asks')) return json({ asks: [] })
      if (path.includes('/api/v1/runtime/resolved')) {
        return json({
          generated_at: '2026-12-02T00:00:00Z',
          config_path: 'config/runtime.toml',
          default_runtime_id: 'openai.gpt5',
          default_route: 'default',
          lanes: [],
          runtimes: [],
          assignments: [],
        })
      }
      if (path.includes('/api/v1/runtime/accounts')) {
        return json({ generated_at_iso: '2026-12-02T00:00:00Z', source: 'runtime.toml', provider_usage_windows_since: 1_795_200_000, provider_usage_windows: [] })
      }
      if (path.includes('/api/v1/runtime/metrics')) {
        return json({ state: 'ready', window_minutes: 1440, observed_at: 1_795_200_000, attributed_entries: 0, unattributed_entries: 0, runtimes: [] })
      }
      if (path.includes('/api/v1/dashboard/shell')) {
        return json({ scorecard_24h: { unanswered_rejections: 0, oldest_unanswered_rejection_at: null } })
      }
      // The refresh button also asks the shell to read its three queues again.
      if (path.includes('/api/v1/dashboard/gate')) return json({ approval_queue: [] })
      if (path.startsWith('/graphql')) {
        if (path.includes('PulseGoalsQuery')) {
          return unavailable === 'all' ? fail() : json({
            data: {
              goals: {
                __typename: 'GoalsSnapshot',
                pendingApprovalsTotal: 0,
                goals: [{
                  id: 'R29hbDpnMQ==',
                  goalId: 'g1',
                  title: `Goal ${revision}`,
                  phase: { kind: 'EXECUTING' },
                  updatedAt: '2026-12-07T00:00:00Z',
                  linkedTaskSummary: { total: 0, done: 0, awaitingVerification: 0 },
                  pendingApprovalCount: 0,
                  linkedKeeperNames: [],
                }],
              },
            },
          })
        }
        return json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
      }
      if (path.includes('/api/v1/verification/requests')) return json({ requests: [] })
      return json({})
    }))

    const { container, getAllByText, getByRole, findByRole } = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const expectLists = (value: string) => {
      expect(container.textContent).toContain(`keeper-${value}`)
      expect(container.textContent).toContain(`Handoff ${value}`)
      expect(container.textContent).toContain(`Goal ${value}`)
    }
    await waitFor(() => expectLists('first'))

    const attention = getByRole('region', { name: '주의 필요 대기열' })
    const activeKeepers = container.querySelector('[data-kpi-id="active_keepers"]')
    await waitFor(() => expect(attention.textContent).toContain('처리가 필요한 대기 항목이 없습니다.'))

    unavailable = 'keepers'
    fireEvent.click(await findByRole('button', { name: '새로고침' }))
    await waitFor(() => {
      expect(attention.textContent).toContain('Keeper 상태 갱신 실패')
      expect(attention.textContent).toContain('대기열을 확정할 수 없습니다')
      expect(activeKeepers?.textContent).toContain('마지막 조회 · 갱신 실패')
    })
    expect(attention.textContent).not.toContain('처리가 필요한 대기 항목이 없습니다.')
    expectLists('first')

    unavailable = 'all'
    fireEvent.click(await findByRole('button', { name: '새로고침' }))
    await waitFor(() => expect(getAllByText('갱신 실패')).toHaveLength(3))
    expectLists('first')

    unavailable = 'none'
    revision = 'second'
    fireEvent.click(await findByRole('button', { name: '새로고침' }))
    await waitFor(() => expectLists('second'))
    expect(container.textContent).not.toContain('갱신 실패')
    expect(attention.textContent).toContain('처리가 필요한 대기 항목이 없습니다.')
  })

  it('clamps /api/v1/dashboard/keeper-costs?window=1440 on 7d and 30d windows (P1-4)', async () => {
    const requestedUrls: string[] = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) => {
        requestedUrls.push(String(input))
        return new Response(JSON.stringify({ keepers: [], pending: [], asks: [], tree: [], posts: [], data: {} }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }),
    )

    await loadPulseBundle('30d', 'manual')
    expect(requestedUrls).toContain('/api/v1/dashboard/keeper-costs?window=1440')
    expect(requestedUrls.some((u) => u.includes('keeper-costs?window=43200'))).toBe(false)
    expect(requestedUrls).toContain('/api/v1/dashboard/provider-usage-history?days=14')
  })

  it('keeps the last Keeper costs in the Pulse bundle through a retryable refresh failure; a failed first read stays failed', async () => {
    let costsDown = false
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input)
        if (url.includes('/api/v1/dashboard/keeper-costs')) {
          if (costsDown) {
            return new Response(JSON.stringify({ error: 'costs computation timed out' }), {
              status: 504,
              headers: { 'Content-Type': 'application/json' },
            })
          }
          return new Response(
            JSON.stringify({ keepers: [{ keeper_name: 'k1', total_cost_usd: 3.5, cost_reported_samples: 4, cost_unreported_samples: 0, total_tokens: 1000, sample_count: 4 }] }),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          )
        }
        return new Response(JSON.stringify({ keepers: [], pending: [], asks: [], tree: [], posts: [], data: {} }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }),
    )

    costsDown = true
    await loadPulseBundle('24h', 'manual')
    expect(readPulseBundle('24h').costs).toMatchObject({ kind: 'failed', retryable: true })

    resourceCache.clearAll()
    costsDown = false
    await loadPulseBundle('24h', 'manual')
    expect(readPulseBundle('24h').costs).toMatchObject({ kind: 'value', stale: false })

    costsDown = true
    await loadPulseBundle('24h', 'manual')
    const retained = readPulseBundle('24h').costs
    expect(retained).toMatchObject({ kind: 'value', stale: true, refreshError: { status: 504 } })
    if (retained.kind === 'value') {
      expect(retained.data).toHaveLength(1)
      expect(retained.data[0]!.total_cost_usd).toBe(3.5)
    }
  })

  it('loads all unified Pulse feeds for signed-in members, blocks player sessions, and surfaces partial missing sources honestly', async () => {
    const requestedUrls: string[] = []
    let keeperHealth: 'healthy' | 'failing' = 'failing'
    const mockFetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      requestedUrls.push(url)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/api/v1/dashboard/shell')) {
        return json({ counts: { keepers: 1, configured_keepers: 1, tasks_done_24h: 0 }, groups: [] })
      }
      if (url.includes('/api/v1/gate/keepers')) {
        return json({
          keepers: [
            {
              name: 'code-reviewer-sister',
              status: 'running',
              phase: 'idle',
              health: keeperHealth,
              paused: false,
              keepalive_running: true,
              runtime_id: 'claude-code',
              attention: keeperHealth === 'failing' ? { state: 'blocked', summary: 'provider 429' } : { state: 'clear' },
              runtime_blocker_summary: keeperHealth === 'failing' ? 'provider 429' : null,
            },
          ],
        })
      }
      if (isKeeperToolApprovalsRead(url) || url.includes('/api/v1/keepers/asks')) {
        return new Response(JSON.stringify({ error: 'not found' }), { status: 404, headers: { 'Content-Type': 'application/json' } })
      }
      return json({ keepers: [], points: [], tree: [], posts: [], data: {} })
    })
    vi.stubGlobal('fetch', mockFetch)

    // 1. Player session makes zero workspace fetches (D2 fail-closed)
    authSession.value = makePlayerSession()
    await loadPulseBundle('24h', 'manual')
    expect(requestedUrls).toEqual([])

    // 2. Signed-in worker loads unified member routes (skips admin-only /api/v1/runtime/metrics);
    //    404 approvals/asks render "1건 · 일부 미확인"
    authSession.value = makeSignedInSession({ accountId: 'acc-1', role: 'worker' })
    resourceCache.clearAll()
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      const attn = view.container.querySelector('section[aria-label="주의 필요 대기열"]')
      expect(attn?.textContent).toContain('1건 · 일부 미확인')
      expect(attn?.textContent).toContain('provider 429')
      expect(attn?.querySelector('[data-attention-unchecked="true"]')).not.toBeNull()
    })
    expect(requestedUrls.some((u) => u.includes('/api/v1/gate/keepers'))).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/keeper-costs'))).toBe(true)
    expect(requestedUrls.some(isKeeperToolApprovalsRead)).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/keepers/asks'))).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/runtime/metrics'))).toBe(false)
    // The operator accounts and their history are Admin reads: a worker sends neither and reads one line.
    expect(requestedUrls.some((u) => u.includes('/api/v1/runtime/accounts'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/api/v1/dashboard/provider-usage-history'))).toBe(false)
    expect(view.container.querySelector('[data-testid="pulse-runtime-usage-admin-only"]')?.textContent)
      .toBe('운영자 계정 한도는 admin 만 봅니다')
  })

  it('says how many attention rows the closed queue leaves out, opens all of them, and closes again', async () => {
    const askedAt = Date.now() / 1000
    const pending = Array.from({ length: 13 }, (_, index) => ({
      approvalId: `ap-${index}`,
      keeper: 'sample-keeper',
      toolCallId: `tc-${index}`,
      tool: 'bash',
      question: `Run step ${index}?`,
      // Earlier index = asked longer ago = nearer the head of the queue.
      askedAt: askedAt - (600 - index * 10),
      timeoutSec: 3600,
    }))
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (isKeeperToolApprovalsRead(url)) return json({ data: keeperToolApprovalsData(pending) })
      if (url.includes('/api/v1/keepers/asks')) return json({ asks: [] })
      if (url.includes('/api/v1/runtime/resolved')) return json(EMPTY_RESOLVED)
      return json({ keepers: [], points: [], tree: [], posts: [], data: {} })
    }))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const rows = (): string[] =>
      [...view.container.querySelectorAll('.pulse-attn-row .pulse-attn-detail')].map((el) => el.textContent ?? '')
    const more = (): HTMLButtonElement | null => view.container.querySelector('[data-testid="pulse-attn-more"]')

    await waitFor(() => expect(rows()).toHaveLength(10))
    expect(rows()[0]).toContain('Run step 0?')
    expect(rows().some((detail) => detail.includes('Run step 10?'))).toBe(false)
    expect(more()?.textContent?.trim()).toBe('외 3건 모두 보기')
    expect(more()?.getAttribute('aria-expanded')).toBe('false')
    // Every row carries its own clock: an age pill, and an expiry pill for a timed wait.
    expect(view.container.querySelectorAll('[data-testid="pulse-attn-age"]')).toHaveLength(10)
    expect(view.container.querySelectorAll('[data-testid="pulse-attn-expiry"]')).toHaveLength(10)

    fireEvent.click(more()!)
    await waitFor(() => expect(rows()).toHaveLength(13))
    expect(rows()[12]).toContain('Run step 12?')
    expect(more()?.getAttribute('aria-expanded')).toBe('true')

    fireEvent.click(more()!)
    await waitFor(() => expect(rows()).toHaveLength(10))
  })

  // Pulse's own sources, and the three queues the shell reads.
  // A workspace with no unanswered rejection, as the shell scorecard says it.
  const NO_REJECTIONS = { unanswered_rejections: 0, oldest_unanswered_rejection_at: null }
  // A window with no verdict: what Query.taskLoop answers for a quiet workspace.
  const QUIET_LOOP = {
    __typename: 'TaskLoopSnapshot',
    windowDays: 1,
    generatedAt: '2026-12-06T00:00:00Z',
    windowStart: '2026-12-05T00:00:00Z',
    windowEnd: '2026-12-06T00:00:00Z',
    approved: 0,
    rejected: 0,
    submitToVerdict: null,
    verdictsWithoutSubmission: 0,
    rejectionToNextMove: null,
    rejectionToResubmission: null,
    afterRejection: { resubmitted: 0, released: 0, cancelled: 0, completed: 0, unanswered: 0 },
    unreadableRows: 0,
  }

  const queueFetch = (own: {
    readonly pending?: readonly KeeperToolApprovalWaitFields[]
    readonly asks?: readonly unknown[]
    readonly scorecard?: Readonly<Record<string, unknown>>
    readonly shellStatus?: number
    readonly taskLoop?: Readonly<Record<string, unknown>>
  } = {}) =>
    vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/api/v1/dashboard/shell')) {
        if (own.shellStatus !== undefined) {
          return new Response(JSON.stringify({ error: 'shell unavailable' }), {
            status: own.shellStatus,
            headers: { 'Content-Type': 'application/json' },
          })
        }
        return json({ scorecard_24h: own.scorecard ?? NO_REJECTIONS })
      }
      if (isKeeperToolApprovalsRead(url)) return json({ data: keeperToolApprovalsData(own.pending) })
      if (url.includes('/api/v1/keepers/asks')) return json({ asks: own.asks ?? [] })
      if (url.includes('/api/v1/runtime/resolved')) return json(EMPTY_RESOLVED)
      if (url.includes('/api/v1/dashboard/gate')) return json({ approval_queue: [] })
      if (url.includes('/graphql')) {
        if (url.includes('pulseTaskLoopQuery')) {
          return json({ data: { taskLoop: own.taskLoop ?? QUIET_LOOP } })
        }
        return json({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            goals: { __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [] },
          },
        })
      }
      if (url.includes('/api/v1/verification/requests')) return json({ requests: [] })
      return json({ keepers: [], points: [], tree: [], posts: [], data: {} })
    })

  const heldGate = (id: string, phase: string, requestedAt: number) => ({
    id,
    keeper: 'sample-keeper',
    toolName: 'masc_git_push',
    phase,
    waitingSec: null,
    requestedAt,
    workspaceId: 'default',
  })
  const submitted = (id: string, review: ReviewObservation, waitingSinceMs: number) => ({
    requestId: id,
    taskId: `task-${id}`,
    title: 'Verify the fix',
    worker: 'other-keeper',
    waitingSinceMs,
    review,
    workspaceId: 'default',
  })

  it('lists the shell rows that rest on a person among its own rows, in one order, and goes to where each is decided', async () => {
    const nowSec = Date.now() / 1000
    const isoAt = (sec: number): string => new Date(sec * 1000).toISOString().replace(/\.\d+Z$/, 'Z')
    pendingGateApprovals.value = [
      heldGate('gate-human', 'human_required', nowSec - 7200),
      // Auto Judge is deciding this one: nobody is asked.
      heldGate('gate-judging', 'judging', nowSec - 9000),
    ]
    pendingGoalConfirmations.value = [{
      goalId: 'goal-1',
      title: 'Ship the release',
      updatedAt: isoAt(nowSec - 3600),
      workspaceId: 'default',
    }]
    pendingVerifications.value = [
      submitted('stopped', { kind: 'stopped', cause: 'not_reviewed', detail: 'no evaluator runtime' }, (nowSec - 600) * 1000),
      // Under review: on the quick peek, not here.
      submitted('running', { kind: 'running', detail: null }, (nowSec - 8000) * 1000),
    ]
    vi.stubGlobal('fetch', queueFetch({
      // Asked a moment ago and lapses in five minutes: ahead of the Gate row that has sat for two hours.
      pending: [{
        approvalId: 'ap-1', keeper: 'sample-keeper', toolCallId: 'tc-1', tool: 'bash',
        question: 'Run the step?', askedAt: nowSec - 20, timeoutSec: 300,
      }],
      // Older than the Goal's last change: between the held calls and the Goal.
      asks: [{ ask_id: 'ask-1', keeper: 'sample-keeper', asked_at: nowSec - 5400, questions: [{ question_id: 'q1', prompt: 'Which branch?' }] }],
    }))
    const onNavigate = vi.fn()
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
    )
    const rows = (): HTMLElement[] => [...view.container.querySelectorAll<HTMLElement>('.pulse-attn-row')]
    const text = (row: HTMLElement, selector: string): string => row.querySelector(selector)?.textContent?.trim() ?? ''

    await waitFor(() => expect(rows()).toHaveLength(5))
    expect(rows().map((row) => text(row, '.pulse-attn-title').replace(/\s*\(\d+\)$/, ''))).toEqual([
      '⚠ 도구 승인 요청 · bash',
      '⚠ Channel Gate 승인 요청 · masc_git_push',
      'Keeper 질문',
      'Goal 완료 확인 · Ship the release',
      '검증이 판정 없이 멈춤 · Verify the fix',
    ])
    expect(rows().slice(1).map((row) => text(row, '.pulse-attn-detail'))).toEqual([
      'sample-keeper · Auto Judge 완료 · Human 판단 필요',
      'sample-keeper · Which branch?',
      'goal-1',
      'task-stopped · by=other-keeper · 판정을 받지 못함 · no evaluator runtime',
    ])
    // Every row has an instant, so no age pill is the one a row without a time shows.
    const ages = [...view.container.querySelectorAll('[data-testid="pulse-attn-age"]')].map((el) => el.textContent?.trim())
    expect(ages).toHaveLength(5)
    expect(ages).not.toContain(formatRelativeAge(null))
    // Only the tool approval has a deadline.
    expect(view.container.querySelectorAll('[data-testid="pulse-attn-expiry"]')).toHaveLength(1)
    // The two rows left out are surfaced as a compact pill with total count and full breakdown in title/aria-label.
    const elsewherePill = view.container.querySelector('[data-attention-elsewhere="true"]')
    expect(elsewherePill?.textContent?.trim()).toBe('판정 대기 2건')
    expect(elsewherePill?.getAttribute('title'))
      .toBe('목록 밖: 판정 중인 Channel Gate 1건 · 판정을 기다리는 검증 1건 (Inbox · Tasks 에 있음)')
    expect(elsewherePill?.getAttribute('aria-label'))
      .toBe('목록 밖: 판정 중인 Channel Gate 1건 · 판정을 기다리는 검증 1건 (Inbox · Tasks 에 있음)')

    const go = (row: HTMLElement): void => {
      fireEvent.click([...row.querySelectorAll('button')].find((button) => button.textContent?.trim() === '이동')!)
    }
    for (const row of rows().slice(1)) go(row)
    expect(onNavigate.mock.calls.map(([route]) => route))
      .toEqual(['/work/inbox', '/work/inbox', '/work/inbox', '/work/tasks'])
  })

  it('lists the rejections nobody has answered as one row that opens their filter in Work', async () => {
    const oldest = new Date(Date.now() - 2 * 3600 * 1000).toISOString()
    vi.stubGlobal('fetch', queueFetch({ scorecard: { unanswered_rejections: 2, oldest_unanswered_rejection_at: oldest } }))
    const onNavigate = vi.fn()
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
    )
    const rows = (): HTMLElement[] => [...view.container.querySelectorAll<HTMLElement>('.pulse-attn-row')]
    await waitFor(() => expect(rows()).toHaveLength(1))
    const [row] = rows()
    expect(row?.querySelector('.pulse-attn-title')?.textContent?.trim()).toBe('답 없는 반려 · Task 2개')
    // The row asks nobody for a decision: it is not a warning, and alone it does not turn the queue's pill to one.
    expect(row?.getAttribute('data-sev')).toBe('info')
    const pill = [...view.container.querySelectorAll<HTMLElement>('[aria-label="주의 필요 대기열"] .pulse-pill')]
      .find((each) => each.textContent?.trim() === '1건')
    expect(pill?.getAttribute('data-tone')).toBe('info')
    expect(row?.querySelector('[data-testid="pulse-attn-age"]')?.textContent?.trim()).toBe('2h')
    row?.querySelector<HTMLButtonElement>('.btn-primary')?.click()
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks?view=rejected')
  })

  it('does not call the queue empty when the scorecard names no count of unanswered rejections', async () => {
    vi.stubGlobal('fetch', queueFetch({ scorecard: {} }))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() =>
      expect(view.container.querySelector('[data-attention-unchecked="true"]')?.textContent ?? '')
        .toContain('답 없는 반려 (미확인)'))
    expect(view.container.querySelector('.pulse-attn-list')).toBeNull()
    expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).toBeNull()
  })

  it('shows the verification loop of the page window', async () => {
    const mockFetch = queueFetch({
      taskLoop: {
        ...QUIET_LOOP,
        approved: 3,
        rejected: 1,
        submitToVerdict: { samples: 4, p50Seconds: 300, p90Seconds: 1800 },
        afterRejection: { ...QUIET_LOOP.afterRejection, unanswered: 1 },
      },
    })
    vi.stubGlobal('fetch', mockFetch)
    const onNavigate = vi.fn()
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
    )
    const card = () => view.container.querySelector<HTMLElement>('[data-testid="pulse-task-loop"]')
    const row = (id: string) => card()?.querySelector(`[data-loop-row="${id}"] .pulse-kv-v`)?.textContent?.trim()
    await waitFor(() => expect(row('verdicts')).toBe('승인 3 · 반려 1 (반려 25%)'))
    expect(row('submit_to_verdict')).toBe('p50 5분 · p90 30분 (4건)')
    expect(row('after_rejection')).toBe('재제출 0 · 놓음 0 · 취소 0 · 완료 0 · 답 없음 1')
    // The request passes the closed TaskLoopWindow enum variable; the server has no default.
    const loopCalls = mockFetch.mock.calls
      .map(([input]) => String(input))
      .filter((url) => url.includes('pulseTaskLoopQuery'))
    expect(loopCalls).toHaveLength(1)
    expect(JSON.parse(new URL(loopCalls[0]!, 'http://localhost').searchParams.get('variables') ?? '{}'))
      .toEqual({ window: 'DAY' })
    fireEvent.click(card()!.querySelector('button')!)
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks?view=rejected')
  })

  it('says the window holds no verdict instead of drawing rows of zeros', async () => {
    vi.stubGlobal('fetch', queueFetch())
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() =>
      expect(view.container.querySelector('[data-testid="pulse-task-loop-empty"]')?.textContent?.trim())
        .toBe('판정 기록 없음'))
    expect(view.container.querySelector('[data-loop-row]')).toBeNull()
    expect(view.container.querySelector('[data-testid="pulse-task-loop-unreadable"]')).toBeNull()
  })

  it('keeps unreadable event-log warnings visible even when the window holds zero verdicts', async () => {
    vi.stubGlobal('fetch', queueFetch({
      taskLoop: { ...QUIET_LOOP, unreadableRows: 3 },
    }))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() =>
      expect(view.container.querySelector('[data-testid="pulse-task-loop-unreadable"]')?.textContent?.trim())
        .toBe('이벤트 3줄을 읽지 못해 빠졌습니다.'))
    expect(view.container.querySelector('[data-testid="pulse-task-loop-empty"]')?.textContent?.trim())
      .toBe('판정 기록 없음')
  })

  it('reports an event log the server could not read as a failed loop read, not as an empty window', async () => {
    vi.stubGlobal('fetch', queueFetch({
      taskLoop: {
        __typename: 'TaskLoopUnreadable',
        windowDays: 1,
        generatedAt: '2026-12-06T00:00:00Z',
        error: 'permission denied',
      },
    }))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const card = () => view.container.querySelector<HTMLElement>('[data-testid="pulse-task-loop"]')
    await waitFor(() =>
      expect(card()?.querySelector('[role="alert"]')?.textContent).toContain('이벤트 기록을 읽지 못했습니다: permission denied'))
    expect(card()?.querySelector('[data-testid="pulse-task-loop-empty"]')).toBeNull()
  })

  it('reports a scorecard read that failed and does not call the queue empty', async () => {
    vi.stubGlobal('fetch', queueFetch({ shellStatus: 500 }))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const alerts = (): string =>
      [...view.container.querySelectorAll('[role="alert"]')].map((alert) => alert.textContent ?? '').join('\n')
    await waitFor(() => expect(alerts()).toContain('답 없는 반려 조회 실패'))
    expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).toBeNull()
  })

  it('follows the shell queues after it is on screen', async () => {
    vi.stubGlobal('fetch', queueFetch())
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const titles = (): string[] =>
      [...view.container.querySelectorAll('.pulse-attn-row .pulse-attn-title')].map((el) => el.textContent?.trim() ?? '')
    const empty = (): Element | null => view.container.querySelector('[data-testid="pulse-attn-empty"]')
    await waitFor(() => expect(empty()).not.toBeNull())

    pendingGateApprovals.value = [heldGate('gate-1', 'blocked', Date.now() / 1000 - 30)]
    await waitFor(() => expect(titles()).toEqual(['⚠ Channel Gate 승인 요청 · masc_git_push']))
    expect(empty()).toBeNull()

    // A row Auto Judge is deciding is not in the list, and the queue says one is elsewhere.
    pendingGateApprovals.value = [heldGate('gate-1', 'judging', Date.now() / 1000 - 30)]
    await waitFor(() => expect(titles()).toEqual([]))
    const gateElsewhere = view.container.querySelector('[data-attention-elsewhere="true"]')
    expect(gateElsewhere?.textContent?.trim()).toBe('판정 대기 1건')
    expect(gateElsewhere?.getAttribute('title'))
      .toBe('목록 밖: 판정 중인 Channel Gate 1건 (Inbox · Tasks 에 있음)')

    pendingGateApprovals.value = []
    await waitFor(() => expect(view.container.querySelector('[data-attention-elsewhere="true"]')).toBeNull())
    expect(titles()).toEqual([])
    expect(empty()?.textContent).toBe('처리가 필요한 대기 항목이 없습니다.')
  })

  it('does not call the queue empty while a shell source is unread, and reports one that failed', async () => {
    hitlSourceStatus.value = {
      ...SHELL_SOURCES_READ,
      gate: { kind: 'unread' },
      planning: { kind: 'failed', message: 'HTTP 503' },
      verification: { kind: 'partial', message: '읽기 불가 3건' },
    }
    // The shell's first read is out: the unread queue is loading, not unchecked.
    hitlLoading.value = true
    vi.stubGlobal('fetch', queueFetch())
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const unchecked = (): string =>
      view.container.querySelector('[data-attention-unchecked="true"]')?.textContent ?? ''
    const alerts = (): string =>
      [...view.container.querySelectorAll('[role="alert"]')].map((alert) => alert.textContent ?? '').join('\n')
    await waitFor(() => expect(unchecked()).toContain('검증 대기 (일부만 확인: 읽기 불가 3건)'))
    expect(unchecked()).not.toContain('Channel Gate')
    expect(alerts()).toContain('Goal 확인 조회 실패: HTTP 503')
    expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).toBeNull()

    // The read came back without that queue: now it is unchecked.
    hitlLoading.value = false
    await waitFor(() => expect(unchecked()).toContain('Channel Gate (조회 대기)'))
    expect(view.container.querySelector('.pulse-attn-list')).toBeNull()
    expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).toBeNull()

    // Once the shell has read all three, the queue shows a concise empty message.
    hitlSourceStatus.value = SHELL_SOURCES_READ
    await waitFor(() =>
      expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')?.textContent)
        .toBe('처리가 필요한 대기 항목이 없습니다.'))
  })

  it('reads the shell queues again from its refresh button', async () => {
    hitlSourceStatus.value = { ...SHELL_SOURCES_READ, gate: { kind: 'failed', message: 'HTTP 503' } }
    const fetchMock = queueFetch()
    vi.stubGlobal('fetch', fetchMock)
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const alerts = (): string =>
      [...view.container.querySelectorAll('[role="alert"]')].map((alert) => alert.textContent ?? '').join('\n')
    const asked = (path: string): number =>
      fetchMock.mock.calls.filter(([input]) => String(input).includes(path)).length
    await waitFor(() => expect(alerts()).toContain('Channel Gate 조회 실패: HTTP 503'))
    // Coming on screen reads Pulse's own sources and leaves the shell's alone.
    expect(asked('/api/v1/dashboard/gate')).toBe(0)

    fireEvent.click(await view.findByRole('button', { name: '새로고침' }))
    await waitFor(() => expect(hitlSourceStatus.value.gate).toEqual({ kind: 'ok' }))
    expect(asked('/api/v1/dashboard/gate')).toBe(1)
    expect(asked('ShellPlanningAwaitingGoalsQuery')).toBe(1)
    expect(asked('/api/v1/verification/requests')).toBe(1)
    await waitFor(() => expect(alerts()).not.toContain('Channel Gate 조회 실패'))
  })

  // The server refuses both Admin reads with 403; the whoami the transport
  // sends on a 403 answers with `whoamiRole` for the same account.
  const refusedAccountsFetch = (whoamiRole: 'admin' | 'worker') => vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
    if (url.includes('/api/v1/auth/whoami')) {
      return json({ principal: { kind: 'human', id: 'acct-admin-1' }, role: whoamiRole })
    }
    if (url.includes('/api/v1/runtime/accounts') || url.includes('/api/v1/dashboard/provider-usage-history')) {
      return json({ error: ACCOUNTS_REFUSAL }, 403)
    }
    if (url.includes('/api/v1/runtime/resolved')) return json(EMPTY_RESOLVED)
    return json({ keepers: [], points: [], tree: [], posts: [], data: {} })
  })

  it('shows a 403 to an Admin session as a failed accounts read while the role re-check keeps Admin', async () => {
    const fetchMock = refusedAccountsFetch('admin')
    vi.stubGlobal('fetch', fetchMock)
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      const usageCard = view.container.querySelector('[data-testid="pulse-runtime-usage"]')
      expect(usageCard?.querySelector('[role="alert"]')?.textContent).toContain(ACCOUNTS_REFUSAL)
      expect(fetchMock.mock.calls.some(([input]) => String(input).includes('/api/v1/auth/whoami'))).toBe(true)
    })
    expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'admin' })
    expect(view.container.querySelector('[data-testid="pulse-runtime-usage-admin-only"]')).toBeNull()
  })

  it('ends on the admin-only line when the role re-check after a 403 finds the session lost Admin', async () => {
    vi.stubGlobal('fetch', refusedAccountsFetch('worker'))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
      expect(view.container.querySelector('[data-testid="pulse-runtime-usage-admin-only"]')).not.toBeNull()
    })
    expect(view.container.textContent).not.toContain(ACCOUNTS_REFUSAL)
  })

  it('surfaces World Memory / Candle errors with alert role without claiming empty keepers on fleet failure', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-pulse-err', role: 'admin' })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/api/v1/memory/world') || url.includes('/api/v1/candle/ledger') || url.includes('/api/v1/gate/keepers')) {
        return new Response(JSON.stringify({ error: 'backend timeout' }), {
          status: 503,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(JSON.stringify({}), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }))

    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      const alerts = [...view.container.querySelectorAll('[role="alert"]')].map((el) => el.textContent ?? '')
      expect(alerts.some((t) => t.includes('플릿 조회 실패'))).toBe(true)
      expect(alerts.some((t) => t.includes('World Memory 조회 실패'))).toBe(true)
      expect(alerts.some((t) => t.includes('Candle 조회 실패'))).toBe(true)
    })
    expect(view.container.textContent).not.toContain('등록된 Keeper 없음')
  })

  it('folds unmeasured usable runtimes behind a collapsed disclosure when more than two lack balance data and keeps zero inline style', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-pulse-fold', role: 'admin' })
    const now = Math.floor(Date.now() / 1000)
    const accounts = [
      {
        scope: 'provider:openrouter',
        scope_id: 'scope-openrouter',
        credential_source: { kind: 'env' as const, name: 'OPENROUTER_API_KEY' },
        runtime_ids: ['openrouter.claude'] as const,
        credential_state: 'configured' as const,
        providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
        standing: UNVERIFIED,
        state: 'reported' as const,
        windows: [{
          limit_id: null,
          window: { kind: 'provider_label' as const, label: 'account credit balance' },
          utilization: { unit: 'credit_balance' as const, currency: 'USD', total: 100, remaining: 80 },
          resets_at: null,
          observed_at: now - 30,
          source: 'openrouter.credits',
          role: 'counts_other_use' as const,
        }],
      },
      ...['openai', 'anthropic', 'google', 'groq'].map((id) => ({
        scope: `provider:${id}`,
        scope_id: `scope-${id}`,
        credential_source: { kind: 'provider_row' as const, provider: id },
        runtime_ids: [`${id}.default`] as const,
        credential_state: 'configured' as const,
        providers: [{ id, display_name: id.toUpperCase() }],
        standing: UNVERIFIED,
        state: 'not_reported_since_start' as const,
        windows: [],
      })),
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) => new Response(JSON.stringify(data), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
      if (url.includes('/api/v1/runtime/resolved')) {
        return json(resolvedFor(accountsOf(accounts)))
      }
      if (url.includes('/api/v1/runtime/accounts')) {
        return json({
          generated_at_iso: '2026-12-03T00:00:00Z',
          source: 'runtime.toml',
          provider_usage_windows_since: now - 3600,
          provider_usage_windows: accounts,
        })
      }
      return json({ keepers: [], points: [], tree: [], posts: [], pending: [], asks: [] })
    }))

    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      const disclosure = view.container.querySelector<HTMLDetailsElement>('[data-testid="pulse-rt-unmeasured-disclosure"]')
      expect(disclosure).not.toBeNull()
      expect(disclosure?.open).toBe(false)
      expect(disclosure?.querySelector('summary')?.textContent).toContain('잔액 미확인 런타임 4개 보기')
      expect(view.container.querySelector('[data-testid="pulse-rt-tile-openrouter"]')).not.toBeNull()
    })

    const inlineStyled = Array.from(view.container.querySelectorAll('[style]')).filter(
      (el) => !el.closest('.uplot-mount'),
    )
    expect(inlineStyled).toHaveLength(0)
  })

  it('refetches taskLoop on task SSE topic while ignoring unrelated board/keeper_turn/candle SSE topics', async () => {
    const observerListeners = new Set<(frame: observer.ObserverFrame) => void>()
    const spy = vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      observerListeners.add(listener)
      return () => {
        observerListeners.delete(listener)
      }
    })
    const emitObserverFrame = (frame: observer.ObserverFrame) => {
      for (const listener of observerListeners) listener(frame)
    }

    let taskLoopCalls = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (url.includes('/graphql') && url.includes('pulseTaskLoopQuery')) {
        taskLoopCalls += 1
        return json({
          data: {
            taskLoop: {
              __typename: 'TaskLoopSnapshot',
              windowDays: 1,
              generatedAt: '2026-12-06T00:00:00Z',
              windowStart: '2026-12-05T00:00:00Z',
              windowEnd: '2026-12-06T00:00:00Z',
              approved: taskLoopCalls === 1 ? 2 : 7,
              rejected: 0,
              submitToVerdict: null,
              verdictsWithoutSubmission: 0,
              rejectionToNextMove: null,
              rejectionToResubmission: null,
              afterRejection: { resubmitted: 0, released: 0, cancelled: 0, completed: 0, unanswered: 0 },
              unreadableRows: 0,
            },
          },
        })
      }
      if (url.includes('/graphql')) {
        return json({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            goals: { __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [] },
          },
        })
      }
      return json({ keepers: [], points: [], tree: [], posts: [], pending: [], asks: [], data: {} })
    }))

    try {
      const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      await waitFor(() => {
        expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
          .toBe('승인 2 · 반려 0 (반려 0%)')
      })
      expect(taskLoopCalls).toBe(1)

      // Unrelated SSE topics: board, keeper_turn, candle -> 0 taskLoop refetches
      emitObserverFrame({ id: 'b1', event: 'board', data: { topic: 'board' }, raw: '{}' })
      emitObserverFrame({ id: 'k1', event: 'keeper_turn', data: { topic: 'keeper_turn' }, raw: '{}' })
      emitObserverFrame({ id: 'c1', event: 'candle', data: { topic: 'candle' }, raw: '{}' })
      await new Promise((r) => setTimeout(r, 550))
      expect(taskLoopCalls).toBe(1)

      // Task SSE topic -> exactly 1 taskLoop refetch
      emitObserverFrame({ id: 't1', event: 'task', data: { topic: 'task' }, raw: '{}' })
      await waitFor(() => {
        expect(taskLoopCalls).toBe(2)
        expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
          .toBe('승인 7 · 반려 0 (반려 0%)')
      })
    } finally {
      spy.mockRestore()
    }
  })

  it('reads taskLoop again on reconnect and resync, and the refresh button ends only when that read does', async () => {
    const reconnectListeners = new Set<() => void>()
    const resyncListeners = new Set<(reason: string) => void>()
    vi.spyOn(observer, 'subscribeObserverReconnect').mockImplementation((listener) => {
      reconnectListeners.add(listener)
      return () => {
        reconnectListeners.delete(listener)
      }
    })
    vi.spyOn(observer, 'subscribeObserverResync').mockImplementation((listener) => {
      resyncListeners.add(listener)
      return () => {
        resyncListeners.delete(listener)
      }
    })

    const taskLoopOf = (approved: number) => ({
      __typename: 'TaskLoopSnapshot',
      windowDays: 1,
      generatedAt: '2026-12-06T00:00:00Z',
      windowStart: '2026-12-05T00:00:00Z',
      windowEnd: '2026-12-06T00:00:00Z',
      approved,
      rejected: 0,
      submitToVerdict: null,
      verdictsWithoutSubmission: 0,
      rejectionToNextMove: null,
      rejectionToResubmission: null,
      afterRejection: { resubmitted: 0, released: 0, cancelled: 0, completed: 0, unanswered: 0 },
      unreadableRows: 0,
    })
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    let taskLoopCalls = 0
    let resolveManualRead!: (res: Response) => void
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/graphql') && url.includes('pulseTaskLoopQuery')) {
        taskLoopCalls += 1
        // The fourth read is the refresh button's: it stays out until released.
        if (taskLoopCalls === 4) return new Promise<Response>((resolve) => { resolveManualRead = resolve })
        return json({ data: { taskLoop: taskLoopOf(taskLoopCalls + 1) } })
      }
      if (url.includes('/graphql')) {
        return json({
          data: {
            planning: { __typename: 'PlanningSnapshot', goals: [] },
            goals: { __typename: 'GoalsSnapshot', pendingApprovalsTotal: 0, goals: [] },
          },
        })
      }
      return json({ keepers: [], points: [], tree: [], posts: [], pending: [], asks: [], data: {} })
    }))

    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const verdicts = () => view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent
    await waitFor(() => expect(verdicts()).toBe('승인 2 · 반려 0 (반려 0%)'))
    expect(taskLoopCalls).toBe(1)

    act(() => {
      for (const listener of reconnectListeners) listener()
    })
    await waitFor(() => expect(verdicts()).toBe('승인 3 · 반려 0 (반려 0%)'))
    expect(taskLoopCalls).toBe(2)

    act(() => {
      for (const listener of resyncListeners) listener('observer_eof')
    })
    await waitFor(() => expect(verdicts()).toBe('승인 4 · 반려 0 (반려 0%)'))
    expect(taskLoopCalls).toBe(3)

    // The button reads the card too, and says so until that read ends: the
    // rest of the screen answers well within the time the label stays up.
    const refreshButton = view.container.querySelector('button.refresh-btn') as HTMLButtonElement
    fireEvent.click(refreshButton)
    await waitFor(() => expect(taskLoopCalls).toBe(4))
    await new Promise((resolve) => setTimeout(resolve, REFRESH_MIN_BUSY_MS + 300))
    expect(refreshButton.textContent?.trim()).toBe(REFRESH_BUSY_LABEL)

    resolveManualRead(json({ data: { taskLoop: taskLoopOf(9) } }))
    await waitFor(() => expect(verdicts()).toBe('승인 9 · 반려 0 (반려 0%)'))
    await waitFor(() => expect(refreshButton.textContent?.trim()).toBe('새로고침'))
  })
})
