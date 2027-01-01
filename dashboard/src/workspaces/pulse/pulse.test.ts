import { QUIET_LOOP, completeCoverage, quietPulseResponse } from '../../test-support/pulse-graphql'
import { pulseKeeperRows } from '../../test-support/keeper-rows'
import { graphqlOperation } from '../../test-support/graphql-request'
import type { PulseDataWorldMemoryQuery$data } from '../../__generated__/PulseDataWorldMemoryQuery.graphql'
import { makePendingAsk } from '../../test-support/pending-ask'
import { describe, expect, it, vi, beforeEach, afterEach, onTestFinished } from 'vitest'
import {
  isKeepersRosterGqlUrl,
  isKeepersTurnsGqlUrl,
  makeKeepersRosterGqlEnvelope,
  makeKeepersTurnsGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { unreadBoardNote } from '../../lib/board-sources'
import { keeperTurnSeen } from '../../lib/keeper-activity'
import { makeRosterKeeper } from '../keepers/keeper-screens.test-fixture'
import { buildLanesList } from '../lanes/lanes-model'
import type { KeeperTurnRead } from '../runtime/running-turns-view'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { render, act, fireEvent, waitFor, cleanup, within } from '@testing-library/react'
import {
  formatObserved,
  observedAbsent,
  observedFailed,
  observedLoading,
  observedValue,
  resourceCache,
  type Observed,
} from '../../core/resource-cache'
import { READ_LATE_AFTER_MS } from '../../core/late-read'
import { resetTimeWindowForTests, setTimeWindow, timeWindow } from '../../core/time-window'
import { ok } from '../../lib/result'
import { taskLoopReadOf } from './pulse-task-loop-reads'
import * as observer from '../../core/observer'
import { resetObserverStateForTests } from '../../core/observer'
import { resetAuthStateForTests, authSession, bumpSessionEpoch } from '../../core/auth'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { gqlAwaitingGoal, readAwaitingGoals } from '../../test-support/awaiting-goals'
import {
  keeperToolApprovalsData,
  type KeeperToolApprovalWaitFields,
} from '../../test-support/keeper-tool-approvals'
import { isRuntimeResolvedGqlUrl, runtimeResolvedGqlBody } from '../../test-support/runtime-resolved-graphql'
import {
  buildAttentionQueue,
  buildCompanyFleetGroups,
  buildPulseKpis,
  buildTeamHandoffPulse,
  failingStreakLabel,
  keeperActivities,
  formatCompactCount,
  formatRelativeAge,
  observeKeeperContextPct,
} from './pulse-model'
import {
  PULSE_CACHE_KEYS,
  PULSE_NOTICE_DELAY_MS,
  loadPulseBundle,
  loadPulseKeepersAfterChange,
  loadPulseSourcesAfterChange,
  readPulseBundle,
} from './pulse-data'
import {
  hitlLoading,
  hitlSourceStatus,
  pendingApprovals,
  pendingAsks,
  pendingGateApprovals,
  pendingVerifications,
  resetShellStateForTests,
  type HitlSourceStatusMap,
  type PendingApprovalItem,
  type PendingAskItem,
} from '../../shell/shell-state'
import type { ReviewObservation } from '../../lib/review-observation'
import {
  gqlCandleLedgerReady,
  isPulseCandleLedgerRead,
} from '../../test-support/candle-graphql'
import {
  isRuntimeAccountsGqlUrl,
  runtimeAccountsForbiddenGqlBody,
  runtimeAccountsGqlBody,
  isProviderUsageHistoryGqlUrl,
} from '../../test-support/runtime-accounts-graphql'
import { PulseWorkspace } from './index'
import { askTarget } from '../../api/keeper-ask-target'
import { ROUTE, inboxItemPath } from '../../routes/paths'
import { REFRESH_BUSY_LABEL, REFRESH_MIN_BUSY_MS } from '../../components/primitives/refresh-button'
import type { PulseKeeperRow } from './types'

// A workspace with no unanswered rejection, as Query.dashboardShell says it.
const NO_REJECTIONS = {
  tasksDone24h: 0,
  tasksAwaitingVerification: 0,
  tasksInProgress: 0,
  unansweredRejections: 0,
  oldestUnansweredRejectionAt: null,
  turns24h: null,
  turns24hCoverage: null,
  verificationsPassed24h: null,
  verificationsRejected24h: null,
}
import type { ProviderUsageScope, RuntimeAccountsPayload, RuntimeResolvedPayload } from '../runtime/types'
import { standingOf, UNVERIFIED } from '../runtime/runtime-standing.test-fixture'
import { formatMilliCandleObserved } from '../../api/keeper-diagnostics'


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
    directory_issue: null,
    boot_refusal: null,
    ...overrides,
  }
}

/** A tool call the shell holds for an operator. */
function heldCall(over: Partial<PendingApprovalItem> = {}): PendingApprovalItem {
  return {
    approvalId: 'ap-1',
    keeper: 'sample-keeper',
    toolCallId: 'tc-1',
    tool: 'bash',
    args: '{}',
    question: 'Run the step?',
    because: '',
    askedAt: 1_700_000_000,
    timeoutSec: 300,
    workspaceId: 'default', pushedToOperator: null, viewerCanAnswer: true,
    revision: 'ap-1:1',
    ...over,
  }
}

/** A Keeper ask the shell holds as open. */
function openAsk(over: Partial<PendingAskItem> = {}): PendingAskItem {
  return makePendingAsk({ keeper: 'sample-keeper', prompt: 'Which branch?', askedAt: 1_700_000_000, ...over })
}

const USAGE_NOW = 1_700_000_000

/** The words a server 403 carries; a view that shows the failed read shows them. */
const ACCOUNTS_REFUSAL = 'operator accounts refused for this session'

const EMPTY_RESOLVED: RuntimeResolvedPayload = {
  runtimes: [],
  lanes: [],
  exact_lanes: { state: 'read', lanes: [] },
  assignments: [],
}

type AccountFields = 'scope_id' | 'credential_source' | 'standing' | 'account_fact_noted_at'
type AccountRow = Omit<ProviderUsageScope, AccountFields | 'runtime_ids'>
  & Partial<Pick<ProviderUsageScope, AccountFields>>
  & { readonly runtime_ids: readonly [string, ...string[]] }

/** `Query.runtimeAccounts` for accounts the runtime config uses: each lists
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
        account_fact_noted_at: null,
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
      max_output_tokens: null,
      is_local: false,
      quota_rest: null,
      account_fact_noted_at: null,
      standing: UNVERIFIED,
      last_success: null,
    }))),
  }
}

describe('Pulse Workspace — Model & Formatters', () => {
  it('formats compact counts with exact tooltips and preserves zero vs absent', () => {
    expect(formatCompactCount(63_200_000)).toEqual({ short: '63.2M', exact: '63,200,000' })
    expect(formatCompactCount(400_000)).toEqual({ short: '400k', exact: '400,000' })
    expect(formatCompactCount(0)).toEqual({ short: '0', exact: '0' })

    for (const bad of [NaN, Infinity, -1, 1.5, Number.MAX_SAFE_INTEGER + 1]) {
      expect(formatCompactCount(bad)).toEqual({ short: '미확인', exact: '미확인' })
    }
    const zeroCtx = observeKeeperContextPct(makeKeeper({ context_ratio: 0 }))
    expect(formatObserved(zeroCtx, (v) => `${v}%`)).toBe('0%')

    const absentCtx = observeKeeperContextPct(makeKeeper({ context_ratio: null, context_unavailable_reason: 'no_turn' }))
    expect(formatObserved(absentCtx, (v) => `${v}%`)).toBe('없음')
  })

  it('builds the three hero cards; accounts and cost are the Quotas line (RFC quotas D10)', () => {
    const kpis = buildPulseKpis({
      shell: observedValue({
        generated_at: null,
        project: 'masc',
        version: '0.81.0',
        configured_keepers: 4,
        scorecard: {
          tasks_done_24h: 12,
          tasks_awaiting_verification: 3,
          tasks_in_progress: 2,
          unanswered_rejections: null,
          oldest_unanswered_rejection_at: null,
          turns_24h: 400_000,
          turns_coverage: completeCoverage(400_000, 4),
          verifications_passed_24h: 10,
          verifications_rejected_24h: 1,
        },
        groups: [],
      }),
      keepers: observedValue([makeKeeper(), makeKeeper({ name: 'e-masc-the-leader', health: 'failing' })]),
      activities: observedValue(new Map()),
      costs: observedValue([
        { keeper_name: 'code-reviewer-sister', records_missing: false, total_cost_usd: null, cost_reported_samples: 0, cost_unreported_samples: 5, total_tokens: 63_200_000, tokens_samples: { reported: 5, unreported: 0, unread: 0 }, sample_count: 5 },
      ]),
    })

    expect(kpis).toHaveLength(3)
    expect(kpis.map((k) => k.id)).toEqual(['active_keepers', 'tasks_24h', 'turns_24h'])
    expect(formatObserved(kpis[2]!.value)).toBe('400k')
    expect(kpis[2]!.secondary).toBe('63.2M tokens')
  })

  it('counts the Keepers that run a turn now as Lanes does, and says apart how many are on', () => {
    const turn = (active: boolean): KeeperTurnRead => ({
      status: 'ok',
      active: active ? { lane: 'autonomous', owner_key: 'o', started_at_unix: 100, preview: null } : null,
    })
    const rows = [
      makeKeeper({ name: 'works' }),
      makeKeeper({ name: 'waits' }),
      makeKeeper({ name: 'blocked-and-works', attention: { state: 'blocked', summary: 'sign in again' } }),
      makeKeeper({ name: 'paused', paused: true, keepalive_running: false }),
      makeKeeper({ name: 'never-started', keepalive_running: false, declared_only: true }),
    ]
    const read = new Map([
      ['works', turn(true)], ['waits', turn(false)], ['blocked-and-works', turn(true)], ['paused', turn(false)],
    ])
    const card = (turns: Observed<ReadonlyMap<string, KeeperTurnRead>>) => buildPulseKpis({
      shell: observedLoading(),
      keepers: observedValue(rows),
      activities: keeperActivities(rows, turns),
      costs: observedLoading(),
    })[0]!
    const lanes = (turns: ReadonlyMap<string, KeeperTurnRead>) => buildLanesList({
      keepers: rows.map((row) => makeRosterKeeper({
        name: row.name,
        paused: row.paused,
        keepalive_running: row.keepalive_running,
        attention: row.attention,
        active_turn: turns.get(row.name)?.active ?? null,
        ...(keeperTurnSeen(turns.get(row.name), row.declared_only === true) === 'unread' && { turn_unread: true as const }),
      })),
      tasks: [], goals: [], rack: null,
    }).summary

    // Two run a turn. Three are on, one of which waits for its next turn.
    expect(formatObserved(card(observedValue(read)).value)).toBe('2 / 5')
    expect(card(observedValue(read)).secondary).toBe('켜짐 3 · 1 주의 필요')
    expect(lanes(read)).toMatchObject({ runningKeeperCount: 2, unreadTurnCount: 0 })

    // A Keeper the read left out may run one too, so the count is the least there can be.
    const partial = new Map([['works', turn(true)], ['paused', turn(false)]])
    expect(formatObserved(card(observedValue(partial)).value)).toBe('1+ / 5')
    expect(lanes(partial)).toMatchObject({ runningKeeperCount: 1, unreadTurnCount: 2 })

    // Without the turns the card does not fall back on who is on.
    expect(card(observedLoading()).value.kind).toBe('loading')
    const refused = { kind: 'server', status: 500, code: null, message: 'boom', retryable: true } as const
    expect(card(observedFailed(refused))).toMatchObject({ value: { kind: 'failed' }, tone: 'bad' })
  })

  it('keeps unknown task totals unknown when only the other task metric is reported', () => {
    const makeShell = (done: number | null, awaiting: number | null, rejected: number | null) => observedValue({
      generated_at: null,
      project: null,
      version: null,
      configured_keepers: null,
      scorecard: {
        tasks_done_24h: done,
        tasks_awaiting_verification: awaiting,
        tasks_in_progress: null,
        unanswered_rejections: null,
        oldest_unanswered_rejection_at: null,
        turns_24h: null,
        turns_coverage: null,
        verifications_passed_24h: null,
        verifications_rejected_24h: rejected,
      },
      groups: [],
    })
    const makeKpis = (done: number | null, awaiting: number | null, rejected: number | null = 0) => buildPulseKpis({
      shell: makeShell(done, awaiting, rejected),
      keepers: observedAbsent(),
      activities: observedAbsent(),
      costs: observedAbsent(),
    })

    const doneUnknown = makeKpis(null, 3).find((kpi) => kpi.id === 'tasks_24h')!
    expect(formatObserved(doneUnknown.value)).toBe('미보고')
    expect(doneUnknown.secondary).toBe('검증 대기 3')
    expect(doneUnknown.exactTooltip).toBe('검증 대기 3건')

    const awaitingUnknown = makeKpis(4, null).find((kpi) => kpi.id === 'tasks_24h')!
    expect(formatObserved(awaitingUnknown.value)).toBe('4')
    expect(awaitingUnknown.secondary).toBe('검증 대기 미확인')
    expect(awaitingUnknown.exactTooltip).toBe('24h 완료 4건')

    // A day whose rejections could not be counted is not a day without one.
    const tone = (rejected: number | null) => makeKpis(4, 0, rejected).find((kpi) => kpi.id === 'tasks_24h')!.tone
    expect(tone(0)).toBe('ok')
    expect(tone(null)).toBe('default')
  })

  it('sorts attention queue by severity and maps routes accurately', () => {
    const now = 1_700_000_000
    const queue = buildAttentionQueue({
      approvals: [heldCall({ approvalId: 'a1', askedAt: now - 30 })],
      asks: [openAsk({ askId: 'ask1', askedAt: now - 120 })],
      keepers: [makeKeeper({
        name: 'broken-keeper',
        health: 'failing',
        attention: { state: 'blocked', summary: 'provider 429' },
        runtime_blocker_summary: 'provider 429',
      }), makeKeeper({ name: 'refused-keeper', boot_refusal: 'invalid keeper profile' })],
    })

    expect(queue).toHaveLength(4)
    expect(queue.find((q) => q.keeper === 'refused-keeper')?.detail).toBe('invalid keeper profile')
    expect(queue[0]!.severity).toBe('critical')
    expect(queue.find((q) => q.kind === 'approval')?.route).toBe('/work/inbox')
    expect(queue.find((q) => q.keeper === 'broken-keeper')?.route).toBe('/keepers/broken-keeper/chat')
  })

  it('targets the exact Keeper from each Pulse row even when two questions share an ID', () => {
    const askId = ' shared/1?x=# '
    const asks = ['studio', 'sangsu'].map(keeper => openAsk({ askId, keeper }))
    const rows = buildAttentionQueue({ approvals: [], asks, keepers: [] })
    expect(new Set(rows.map(row => row.id)).size).toBe(2)
    for (const ask of asks) {
      const match = rows.find(row => row.keeper === ask.keeper)
      expect(match?.route).toBe(inboxItemPath('keeper_ask', askId, ask.keeper))
    }
  })

  it('lists, within a severity, the row that began earliest first and a row with no time last', () => {
    const now = 1_700_000_000
    const ask = (askId: string, askedAt: number | null) => openAsk({ askId, askedAt })
    const queue = buildAttentionQueue({
      approvals: [heldCall({ approvalId: 'newer-than-all', askedAt: now - 1 })],
      asks: [ask('untimed', null), ask('recent', now - 5), ask('oldest', now - 900), ask('middle', now - 60)],
      keepers: [],
    })
    expect(queue.map((item) => item.id)).toEqual([
      'approval:newer-than-all',
      ...['oldest', 'middle', 'recent', 'untimed'].map(askId => askTarget(openAsk({ askId }))),
    ])
    expect(queue.map((item) => item.sinceSec)).toEqual([now - 1, now - 900, now - 60, now - 5, null])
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
    expect(groups[0]!.turnsInWindow).toBeNull()
    expect(groups[0]!.observedTurns).toBe(4)
    expect(groups[0]!.restedTurnsInWindow).toBe(1)
    expect(groups[0]!.completeKeepers).toBe(0)
    expect(groups[0]!.sparklineData[0]).toHaveLength(48)
    // Prior unobserved slots before known_since must be null (gap), NEVER fabricated 0
    expect(groups[0]!.sparklineData[1]![0]).toBeNull()
    expect(groups[0]!.sparklineData[1]![47]).toBeNull()
  })

  it('keeps missing, shortened, quiet and complete turn histories distinct', () => {
    const nowSec = 1_795_252_000
    const end = Math.floor(nowSec / 1800) * 1800
    const start = end - 47 * 1800
    const recorded = (name: string, known_since: number) => makeKeeper({
      name, recent_turns: { known_since, slots: [] },
    })
    const group = (...keepers: PulseKeeperRow[]) => buildCompanyFleetGroups({
      keepers, shellGroups: [{ group: 'A', keeper_count: 2, keepers: ['a', 'b'] }],
      window: '24h', nowSec,
    })[0]!
    const a = recorded('a', start)
    expect(group(a, recorded('b', start)).turnsInWindow).toBe(0)
    expect(group(a)).toMatchObject({ observedTurns: 0, turnsInWindow: null, targetKeepers: 2 })
    const gap = group(a, recorded('b', start + 1))
    expect(gap.turnsInWindow).toBeNull()
    expect(gap.sparklineData[1]![0]).toBeNull()
    expect(gap.sparklineData[1]![1]).toBe(0)
    expect(group(makeKeeper({ name: 'a' })).observedTurns).toBeNull()
    const keepers = observedValue([a])
    const activities = observedAbsent()
    const costs = observedAbsent()
    const shell = {
      generated_at: null, version: null, project: null, configured_keepers: 2, groups: [],
      scorecard: {
        tasks_done_24h: null, tasks_awaiting_verification: null, tasks_in_progress: null,
        unanswered_rejections: null, oldest_unanswered_rejection_at: null,
        verifications_passed_24h: null, verifications_rejected_24h: null, turns_24h: null,
        turns_coverage: { ...completeCoverage(0), targetKeepers: 2, latestKnownSince: nowSec - 600, completeKeepers: 0 },
      },
    }
    const card = buildPulseKpis({ shell: observedValue(shell), keepers, activities, costs })[2]!
    expect(card.tone).toBe('warn')
    expect(formatObserved(card.value)).toBe('0')
    expect(card.exactTooltip).toContain('1/2')
    expect(card.exactTooltip).toContain('10분')
    const error = { kind: 'server' as const, status: 503, code: null, message: 'unavailable', retryable: true }
    const failed = buildPulseKpis({ shell: observedFailed(error), keepers, activities, costs })[2]!
    expect(failed.value.kind).toBe('failed')
    const retained = buildPulseKpis({
      shell: { kind: 'value', data: shell, stale: true, updatedAt: 1, refreshError: error }, keepers, activities, costs,
    })[2]!
    expect(retained.value).toMatchObject({ kind: 'value', stale: true, updatedAt: 1 })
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

  it('says on the Turns KPI that the Keeper costs refresh failed while keeping the last figures', () => {
    const shell = observedValue({
      generated_at: null,
      project: 'masc',
      version: '0.81.0',
      configured_keepers: 1,
      scorecard: {
        tasks_done_24h: 1,
        tasks_awaiting_verification: 0,
        tasks_in_progress: 0,
        unanswered_rejections: null,
        oldest_unanswered_rejection_at: null,
        turns_24h: 10,
        turns_coverage: completeCoverage(10),
        verifications_passed_24h: 1,
        verifications_rejected_24h: 0,
      },
      groups: [],
    })
    const rows = [
      { keeper_name: 'k1', records_missing: false, total_cost_usd: 14.25, cost_reported_samples: 10, cost_unreported_samples: 0, total_tokens: 400_000, tokens_samples: { reported: 10, unreported: 0, unread: 0 }, sample_count: 10 },
    ]
    const refreshError = {
      kind: 'server' as const,
      status: 504,
      code: null,
      message: 'costs computation timed out',
      retryable: true,
    }
    type KpiInput = Parameters<typeof buildPulseKpis>[0]
    const build = (costs: KpiInput['costs']) => {
      const kpis = buildPulseKpis({ shell, keepers: observedValue([makeKeeper()]), activities: observedAbsent(), costs })
      return { turns: kpis[2]! }
    }

    const fresh = build(observedValue(rows))
    expect(fresh.turns.secondary).toContain('tokens')
    expect(fresh.turns.secondary).not.toContain('갱신 실패')

    const zero = { ...rows[0]!, total_tokens: 0 }
    const measured = build(observedValue([zero]))
    expect(measured.turns.secondary).toBe('0 tokens')
    const partial = build(observedValue([
      { ...zero, tokens_samples: { reported: 7, unreported: 2, unread: 1 } },
      { ...zero, keeper_name: 'k2', total_tokens: null, tokens_samples: { reported: 0, unreported: 10, unread: 0 } },
    ]))
    expect(partial.turns.secondary).toContain('0 tokens')
    expect(partial.turns.secondary).toContain('부분 합계 7건')
    expect(partial.turns.exactTooltip).toContain('미보고 12건')
    expect(partial.turns.exactTooltip).toContain('읽기 불가 1건')
    const noSamples = build(observedValue([]))
    expect(noSamples.turns.secondary).toBe('토큰 표본 없음')
    const broken = build(observedValue([
      { ...zero, total_tokens: null, tokens_samples: { reported: 0, unreported: 0, unread: 10 } },
    ]))
    expect(broken.turns.secondary).toContain('읽기 불가 10건')
    expect(broken.turns.secondary).not.toContain('0 tokens')

    const unread = build(observedValue([
      ...rows,
      { ...rows[0]!, keeper_name: 'k2', records_missing: true, total_tokens: null, tokens_samples: { reported: 0, unreported: 0, unread: 0 }, sample_count: 0 },
    ]))
    expect(unread.turns.secondary).toBe(`${fresh.turns.secondary} (못 읽은 기록이 있는 Keeper 1개)`)

    const retained = build({ kind: 'value', data: rows, stale: true, updatedAt: 0, refreshError })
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
      data: rows.map(row => ({ ...row, total_tokens: null, tokens_samples: { reported: 0, unreported: 10, unread: 0 } })),
      stale: true,
      updatedAt: 0,
      refreshError,
    })
    expect(retainedNoTokens.turns.secondary).toBe('토큰 미보고 (마지막 조회 · 갱신 실패)')

    // A first read that failed is a failure, not unreported tokens.
    const failed = build(observedFailed(refreshError))
    expect(failed.turns.secondary).toBe('토큰 조회 실패')
  })

  it('names whom the Board says a post is for, and nobody for a name that is only quoted', () => {
    const handoffs = buildTeamHandoffPulse(
      [
        {
          postId: 'p1',
          title: 'PR #123 handoff',
          author: 'code-reviewer-sister',
          audience: { __typename: 'BoardAudienceTargets', targets: ['code-reviewer-sister', 'code-reviewer-uncle'] },
          replyCount: 2,
          predecessorCount: 0,
        },
        {
          postId: 'p2',
          title: 'Leader succession',
          author: 'e-masc-the-leader',
          audience: null,
          replyCount: 0,
          predecessorCount: 1,
        },
        {
          postId: 'p3',
          title: 'How `@code-reviewer-uncle` is written',
          author: 'code-reviewer-sister',
          audience: null,
          replyCount: 1,
          predecessorCount: 0,
        },
      ],
      [makeKeeper({ name: 'code-reviewer-sister' }), makeKeeper({ name: 'code-reviewer-uncle' }), makeKeeper({ name: 'e-masc-the-leader' })],
    )

    expect(handoffs).toMatchObject([
      { kind: 'handoff', toKeepers: ['code-reviewer-uncle'], route: '/knowledge/board/p1' },
      { kind: 'succession', toKeepers: [], route: '/knowledge/board/p2' },
      { kind: 'collab', toKeepers: [], route: '/knowledge/board/p3' },
    ])
  })

  it('asks once for the model settings when the server has loaded none, however many Keepers wait for them', () => {
    const runtime_path_rest = { status: 'not_loaded' as const, runtime_id: null, release_at: null, release_basis: null }
    const queue = buildAttentionQueue({
      approvals: [],
      asks: [],
      keepers: ['alpha', 'beta'].map((name) => makeKeeper({ name, runtime_id: null, runtime_path_rest })),
    })
    expect(queue).toHaveLength(1)
    expect(queue[0]).toMatchObject({ keeper: null, severity: 'critical', route: ROUTE.models })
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
        {
          runtime_id: 'ollama_cloud', summary: 'session limit', fault_kind: 'rate_limit', attempt: null, dispatch: null,
          failure_kind: null, failure_detail: null, provider: null, network_kind: null,
        },
      ],
    })
    const queue = buildAttentionQueue({
      approvals: [],
      asks: [],
      keepers: [restingKeeper, pausedOnRestingRuntime, failingKeeper],
    })
    expect(queue).toHaveLength(1)
    expect(queue.some((q) => q.keeper === 'paused-keeper')).toBe(false)
    expect(queue.find((q) => q.keeper === 'resting-keeper')?.title).toContain('모델 휴식')

    const groups = buildCompanyFleetGroups({
      keepers: [restingKeeper, pausedOnRestingRuntime, failingKeeper],
      shellGroups: [],
      window: '24h',
      nowSec: now,
    })
    const restGroup = groups.find((g) => g.keepers.some((k) => k.name === 'resting-keeper'))!
    // The failing one goes on trying and the resting one waits for its model: both are on.
    expect(restGroup.onCount).toBe(2)
    expect(restGroup.restingCount).toBe(1)
    expect(restGroup.okTurnsInWindow).toBe(1)
    expect(restGroup.restedTurnsInWindow).toBe(3)
    expect(restGroup.failedTurnsInWindow).toBe(5)
  })

  it('prioritizes the active review over a previous receipt without rewriting the receipt', () => {
    const active = makeKeeper({
      name: 'check-effect', health: 'failing',
      attention: { state: 'blocked', summary: 'check the published result' },
      last_failure: { cause: 'effect_review_required', at_unix: 3 },
      operator_disposition: 'operator_action_required', operator_disposition_reason: 'config_invalid',
    })
    const [row] = buildAttentionQueue({ approvals: [], asks: [], keepers: [active] })
    expect(row?.detail).toContain('실행 결과 확인')
    expect(row?.detail).not.toContain('operator_action_required')
    expect(row?.raw).toMatchObject({ operator_disposition_reason: 'config_invalid' })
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
      pulseKeeperRows([{ name: 'k', turn_failure_streak: value }])[0]?.turn_failure_streak
    expect(decoded({ count: 63, since: null })).toEqual({ count: 63, since: null })
    expect(decoded({ count: 1, since: 1_780_000_000 })).toEqual({ count: 1, since: 1_780_000_000 })
    expect(decoded({ count: 2 })).toEqual({ count: 2, since: null })
    for (const notAStreak of [
      { count: 0, since: 1 }, { count: -2 }, { count: 2.5 }, null,
    ]) {
      expect(decoded(notAStreak)).toBeNull()
    }
  })

  it('formats decimal-string milli-Candle values without float precision loss', () => {
    expect(formatObserved(formatMilliCandleObserved('1234567890123'))).toBe('1,234,567,890.123')
    expect(formatObserved(formatMilliCandleObserved('0'))).toBe('0.000')
    expect(formatObserved(formatMilliCandleObserved(null))).toBe('없음')
  })
})

// The shell's own poll has read its queues, as it has in the running app
// before Pulse is looked at. These tests do not start that poll.
const SHELL_SOURCES_READ: HitlSourceStatusMap = {
  approvals: { kind: 'ok' },
  asks: { kind: 'ok' },
  addon_asks: { kind: 'ok' },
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
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    resetShellStateForTests()
  })

  it('renders the Hero Strip, the Quotas line, Attention Queue, Fleet Groups, and navigates on click with <1200 DOM nodes', async () => {
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      const operation = graphqlOperation(url, init)
      if (operation === 'PulseDataShellQuery') {
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: '0.1.0' },
              scorecard24h: {
                tasksDone24h: 9,
                tasksAwaitingVerification: 2,
                tasksInProgress: 0,
                unansweredRejections: 0,
                oldestUnansweredRejectionAt: null,
                turns24h: 1250,
                turns24hCoverage: completeCoverage(1250),
                verificationsPassed24h: null,
                verificationsRejected24h: null,
              },
              keeperDirectory: { configuredKeepers: 2, groups: [{ group: 'Core', keeperCount: 2, keepers: ['code-reviewer-sister', 'e-masc-the-leader'] }] },
            },
          },
        })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
          keepers: [
            { name: 'code-reviewer-sister', status: 'running', phase: 'idle', health: 'healthy', attention: { state: 'clear' }, paused: false, keepalive_running: true, runtime_id: 'claude-code', context_ratio: 0.35 },
            { name: 'e-masc-the-leader', status: 'running', phase: 'idle', health: 'failing', attention: { state: 'retrying' }, paused: false, keepalive_running: true, runtime_id: 'codex', context_ratio: 0.78, runtime_blocker_summary: 'rate limited' },
          ],
        }))
      }
      if (operation === 'PulseDataKeeperCostsQuery') {
        return json({
          data: {
            keeperCosts: {
              windowMinutes: 1440,
              keepers: [{
                keeperName: 'code-reviewer-sister',
                recordsRead: 'COMPLETE',
                totalCostUsd: null,
                totalTokens: 400_000,
                sampleCount: 8,
                tokensSamples: { reported: 8, unreported: 0, unread: 0 },
                costSamples: { reported: 0, unreported: 8, unread: 0 },
              }],
            },
          },
        })
      }
      if (isRuntimeResolvedGqlUrl(url)) {
        // The runtimes the accounts below list, all on one Keeper lane.
        const doc = resolvedFor(accountsOf([
          { scope: 'provider:openrouter', runtime_ids: ['openrouter.claude'], credential_state: 'configured', providers: [{ id: 'openrouter', display_name: 'OpenRouter' }], state: 'not_reported_since_start', windows: [] },
          { scope: 'provider:openai', runtime_ids: ['openai.gpt-5'], credential_state: 'configured', providers: [{ id: 'openai', display_name: 'OpenAI' }], state: 'not_reported_since_start', windows: [] },
          { scope: 'provider:xai', runtime_ids: ['xai.grok'], credential_state: 'missing', providers: [{ id: 'xai', display_name: 'xAI' }], state: 'not_reported_since_start', windows: [] },
        ]))
        return json(runtimeResolvedGqlBody({ ...doc, lanes: [{ id: 'main', runtime_ids: doc.runtimes.map((rt) => rt.id) }] }))
      }
      if (isRuntimeAccountsGqlUrl(url)) {
        const now = Math.floor(Date.now() / 1000)
        return json(runtimeAccountsGqlBody([
            {
              scope: 'provider:openrouter',
              credential_source: { kind: 'env', name: 'OPENROUTER_API_KEY' },
              runtime_ids: ['openrouter.claude'] as const,
              scope_id: 'scope-openrouter',
              credential_state: 'configured',
              providers: [{ id: 'openrouter', display_name: 'OpenRouter' }],
              standing: UNVERIFIED,
              account_fact_noted_at: null,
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
              account_fact_noted_at: null,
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
              account_fact_noted_at: null,
              state: 'not_reported_since_start',
              windows: [],
            },
          ], now - 3600))
      }
      if (operation === 'RuntimeMetricsReadQuery') {
        return json({
          data: {
            runtimeMetrics: {
              __typename: 'RuntimeMetricsReady',
              observedAt: Math.floor(Date.now() / 1000),
              windowMinutes: 1440,
              bucketMinutes: 60,
              attributedEntries: 12,
              attributedReadings: 12,
              unattributedEntries: 0,
              runtimes: [
                {
                  runtimeId: 'openai.gpt-5',
                  entryCount: 12,
                  readingCount: 12,
                  errorCount: 0,
                  totalInputTokens: 10_000,
                  totalOutputTokens: 2_000,
                  cachedInput: null,
                  p50LatencyMs: 800,
                  p95LatencyMs: 1500,
                  buckets: [{
                    tsStart: Math.floor(Date.now() / 3_600_000) * 3600,
                    entryCount: 12, errorCount: 0, totalCostUsd: 1.45,
                    inputTokens: 10_000, outputTokens: 2_000, cacheReadTokens: null, cachedInput: null,
                  }],
                },
              ],
            },
          },
        })
      }
      if (operation === 'PulseDataWorldMemoryQuery') {
        return json({
          data: {
            worldMemory: {
              state: 'AVAILABLE',
              digest: { wikiCount: 14 },
              claims: Array.from({ length: 42 }, (_, i) => ({ claimId: `c-${i}` })),
              edges: [{ kind: 'CONTRADICTS' }],
            },
          },
        })
      }
      if (operation === 'PulseDataBoardPostsQuery') {
        return json({
          data: {
            boardPosts: {
              edges: [{ node: {
                id: btoa('BoardPost:b1'),
                postId: 'b1',
                title: 'Review handoff',
                author: 'code-reviewer-sister',
                audience: { __typename: 'BoardAudienceTargets', targets: ['e-masc-the-leader'] },
                replyCount: 2,
                predecessorCount: 0,
              } }],
              unreadableSources: [],
            },
          },
        })
      }
      if (isPulseCandleLedgerRead(input)) {
        return json({
          data: gqlCandleLedgerReady({
            ledgerState: 'MISSING',
            totalEvents: 0,
            policy: {
              configuration: 'OFF',
              disabledReason: null,
              pricingMode: 'OFF',
              halfLife: { mode: 'OFF', halfLifeHours: null, halfLifeSec: null },
            },
          }),
        })
      }
      if (operation === 'PulseGoalsQuery') {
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
                linkedTaskSummary: { __typename: 'GoalLinkedTasksCounted', total: 5, done: 4, awaitingVerification: 1, keeperNames: null },
                pendingApprovalCount: 0,
              }],
            },
          },
        })
      }
      return quietPulseResponse(input, init)
    })
    vi.stubGlobal('fetch', mockFetch)
    pendingApprovals.value = [heldCall({ askedAt: Date.now() / 1000 - 15 })]

    const onNavigate = vi.fn()
    const onInspect = vi.fn()

    const { container, getAllByRole, queryByText } = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${onInspect} />`,
    )

    await waitFor(() => {
      expect(container.querySelectorAll('[data-kpi-id]').length).toBe(3)
      expect(container.textContent).toContain('Ship Proposal A+')
      const goal = container.querySelector('.pulse-goal-row')
      expect(goal?.textContent).toContain('4/5')
      expect(goal?.textContent).toContain('참여 Keeper 미확인')
      expect(getAllByRole('button', { name: '이동' }).length).toBeGreaterThan(0)
    })
    fireEvent.click(getAllByRole('button', { name: '이동' })[0]!)
    expect(onNavigate).toHaveBeenCalledWith('/work/inbox')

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

    // The Quotas line counts as 「지금 실행」 does: one lane holds the three
    // accounts, two not yet called and xAI without its key; the cost is the
    // metrics' sum.
    await waitFor(() => {
      const line = container.querySelector('[data-testid="pulse-quotas-line"]')!
      expect(line.querySelector('[data-part="usable_accounts"]')?.textContent).toContain('쓸 수 있는 계정 2')
      expect(line.querySelector('[data-part="blocked_accounts"]')?.textContent).toContain('막힘 1')
      expect(line.querySelector('[data-part="blocked_accounts"]')?.getAttribute('data-tone')).toBe('warn')
      expect(line.querySelector('[data-part="cost_24h"]')?.textContent).toContain('$1.45')
    })
    fireEvent.click(getAllByRole('button', { name: '지금 실행 열기 →' })[0]!)
    expect(onNavigate).toHaveBeenCalledWith(ROUTE.runtimeQuotas)

    // Zero inline style attributes on Pulse elements (outside uPlot/primitive internals)
    const inlineStyled = Array.from(container.querySelectorAll('[style]')).filter(
      (el) => !el.closest('.uplot-mount'),
    )
    expect(inlineStyled).toHaveLength(0)

  })

  it('keeps Pulse lists visible through retryable refresh failures and replaces them on recovery', async () => {
    let unavailable: 'none' | 'keepers' | 'all' = 'none'
    let revision = 'first'
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const path = String(input)
      const json = (data: unknown, status = 200) => new Response(JSON.stringify(data), {
        status,
        headers: { 'Content-Type': 'application/json' },
      })
      const fail = () => json({ error: 'source temporarily unavailable' }, 503)
      if (isKeepersRosterGqlUrl(path)) {
        return unavailable !== 'none' ? fail() : json(makeKeepersRosterGqlEnvelope({
          keepers: [{ name: `keeper-${revision}`, phase: 'idle', health: 'healthy', attention: { state: 'clear' } }],
        }))
      }
      const operation = graphqlOperation(path, init)
      if (operation === 'PulseDataBoardPostsQuery') {
        return unavailable === 'all' ? fail() : json({
          data: {
            boardPosts: {
              edges: [{ node: {
                id: btoa('BoardPost:b1'),
                postId: 'b1',
                title: `Handoff ${revision}`,
                author: 'code-reviewer-sister',
                audience: { __typename: 'BoardAudienceTargets', targets: ['code-reviewer-uncle'] },
                replyCount: 2,
                predecessorCount: 0,
              } }],
              unreadableSources: [],
            },
          },
        })
      }
      if (operation === 'PulseDataShellQuery') {
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: null },
              scorecard24h: {
                tasksDone24h: 0,
                tasksAwaitingVerification: 0,
                tasksInProgress: 0,
                unansweredRejections: 0,
                oldestUnansweredRejectionAt: null,
                turns24h: null,
                turns24hCoverage: null,
                verificationsPassed24h: null,
                verificationsRejected24h: null,
              },
              keeperDirectory: { configuredKeepers: 0, groups: [] },
            },
          },
        })
      }
      if (operation === 'PulseGoalsQuery') {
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
                linkedTaskSummary: { __typename: 'GoalLinkedTasksUncounted', detail: 'row unread' },
                pendingApprovalCount: 0,
              }],
            },
          },
        })
      }
      return quietPulseResponse(input, init)
    }))

    const { container, getAllByText, getByRole, findByRole, queryByTestId } = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const readAgain = { name: '다시 읽기' }
    const expectLists = (value: string) => {
      expect(container.textContent).toContain(`keeper-${value}`)
      expect(container.textContent).toContain(`Handoff ${value}`)
      expect(container.textContent).toContain(`Goal ${value}`)
    }
    await waitFor(() => expectLists('first'))
    expect(container.querySelector('.pulse-goal-row')?.textContent).toContain('Task 집계 실패')

    const attention = getByRole('region', { name: '주의할 일' })
    const activeKeepers = container.querySelector('[data-kpi-id="active_keepers"]')
    await waitFor(() => expect(attention.textContent).toContain('처리가 필요한 대기 항목이 없습니다.'))

    // Everything on screen was read and follows the server, so there is nothing to press.
    expect(queryByTestId('read-again')).toBeNull()

    unavailable = 'keepers'
    act(() => { observer.rereadMountedViews() })
    await waitFor(() => {
      expect(attention.textContent).toContain('Keeper 상태 갱신 실패')
      expect(attention.textContent).toContain('대기열을 확정할 수 없습니다')
      expect(activeKeepers?.textContent).toContain('마지막 조회 · 갱신 실패')
    })
    expect(attention.textContent).not.toContain('처리가 필요한 대기 항목이 없습니다.')
    expectLists('first')

    unavailable = 'all'
    fireEvent.click(await findByRole('button', readAgain))
    await waitFor(() => expect(getAllByText('갱신 실패')).toHaveLength(3))
    expectLists('first')

    unavailable = 'none'
    revision = 'second'
    fireEvent.click(await findByRole('button', readAgain))
    await waitFor(() => expectLists('second'))
    expect(container.textContent).not.toContain('갱신 실패')
    await waitFor(() => expect(queryByTestId('read-again')).toBeNull())
    expect(attention.textContent).toContain('처리가 필요한 대기 항목이 없습니다.')
  })

  it('reads one day of keeper costs and no provider usage history (RFC quotas D10)', async () => {
    const requestedUrls: string[] = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        requestedUrls.push(String(input))
        return quietPulseResponse(input, init)
      }),
    )

    await loadPulseBundle('manual')
    const costsReq = requestedUrls.find((u) => graphqlOperation(u) === 'PulseDataKeeperCostsQuery')
    expect(costsReq).toBeDefined()
    expect(JSON.parse(new URL(costsReq!, 'http://localhost').searchParams.get('variables') ?? '{}')).toEqual({
      windowMinutes: 1440,
    })
    expect(requestedUrls.some((u) => isProviderUsageHistoryGqlUrl(u) || u.includes('provider-usage-history'))).toBe(false)
  })

  it('asks for fresh Keeper rows on every read, including the read after their notice', async () => {
    const keeperReads: string[] = []
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (graphqlOperation(url, init) === 'PulseDataKeepersQuery') keeperReads.push(url)
        return quietPulseResponse(input, init)
      }),
    )
    const freshAsked = (url: string): unknown =>
      (JSON.parse(new URL(url, 'http://localhost').searchParams.get('variables') ?? '{}') as { fresh?: unknown }).fresh ?? null

    await loadPulseBundle('mount')
    expect(readPulseBundle().keepers.kind).toBe('value')
    // Nothing changed: the rows Pulse holds answer.
    await loadPulseBundle('sse')
    expect(keeperReads).toHaveLength(1)
    // A notice for another Pulse source reads the other sources only.
    resourceCache.invalidateTopic('keeper_turn')
    await loadPulseSourcesAfterChange()
    expect(keeperReads).toHaveLength(1)
    resourceCache.invalidateTopic('keeper_row')
    await loadPulseKeepersAfterChange()
    await loadPulseBundle('manual')

    expect(keeperReads.map(freshAsked)).toEqual([true, true, true])
  })

  it('refuses a short, duplicated or inconsistent daily token window before showing the aggregate', async () => {
    const row = {
      keeperName: 'keeper', recordsRead: 'COMPLETE', sampleCount: 2,
      totalTokens: 0, tokensSamples: { reported: 1, unreported: 0, unread: 1 },
      totalCostUsd: null, costSamples: { reported: 0, unreported: 2, unread: 0 },
    }
    let answer: unknown
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(String(input), init) === 'PulseDataKeeperCostsQuery') {
        return Response.json({ data: { keeperCosts: answer } })
      }
      return quietPulseResponse(input, init)
    }))
    for (answer of [
      { windowMinutes: 60, keepers: [row] },
      { windowMinutes: 1440, keepers: [row, row] },
      ...[
        { keeperName: '' }, { sampleCount: 3 }, { recordsRead: 'FAILED' }, { totalTokens: null },
        { tokensSamples: { reported: 0, unreported: 1, unread: 1 } },
        { tokensSamples: { reported: 1, unreported: -1, unread: 2 } },
        { totalCostUsd: 0 },
      ].map(change => ({ windowMinutes: 1440, keepers: [{ ...row, ...change }] })),
    ]) {
      resourceCache.clearAll()
      await loadPulseBundle('manual')
      expect(readPulseBundle().costs).toMatchObject({ kind: 'failed', error: { code: 'invalid_keeper_costs' } })
    }
  })

  it('keeps the last Keeper costs in the Pulse bundle through a retryable refresh failure; a failed first read stays failed', async () => {
    let costsDown = false
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        if (graphqlOperation(url, init) === 'PulseDataKeeperCostsQuery') {
          if (costsDown) {
            return new Response(JSON.stringify({ error: 'costs computation timed out' }), {
              status: 504,
              headers: { 'Content-Type': 'application/json' },
            })
          }
          return new Response(
            JSON.stringify({
              data: {
                keeperCosts: {
                  windowMinutes: 1440,
                  keepers: [{
                    keeperName: 'k1',
                    recordsRead: 'COMPLETE',
                    totalCostUsd: 3.5,
                    totalTokens: 1000,
                    sampleCount: 4,
                    tokensSamples: { reported: 2, unreported: 1, unread: 1 },
                    costSamples: { reported: 4, unreported: 0, unread: 0 },
                  }],
                },
              },
            }),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          )
        }
        return quietPulseResponse(input, init)
      }),
    )

    costsDown = true
    await loadPulseBundle('manual')
    expect(readPulseBundle().costs).toMatchObject({ kind: 'failed', retryable: true })

    resourceCache.clearAll()
    costsDown = false
    await loadPulseBundle('manual')
    expect(readPulseBundle().costs).toMatchObject({ kind: 'value', stale: false })

    costsDown = true
    await loadPulseBundle('manual')
    const retained = readPulseBundle().costs
    expect(retained).toMatchObject({ kind: 'value', stale: true, refreshError: { status: 504 } })
    if (retained.kind === 'value') {
      expect(retained.data).toHaveLength(1)
      expect(retained.data[0]!.total_cost_usd).toBe(3.5)
      expect(retained.data[0]!.tokens_samples).toEqual({ reported: 2, unreported: 1, unread: 1 })
    }
  })

  it('loads all unified Pulse feeds for signed-in members, blocks player sessions, and surfaces partial missing sources honestly', async () => {
    const requestedUrls: string[] = []
    let keeperHealth: 'healthy' | 'failing' = 'failing'
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'PulseDataShellQuery') {
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: null },
              scorecard24h: { ...NO_REJECTIONS, unansweredRejections: null },
              keeperDirectory: { configuredKeepers: 1, groups: [] },
            },
          },
        })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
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
        }))
      }
      if (isKeepersTurnsGqlUrl(url, init)) {
        return json(makeKeepersTurnsGqlEnvelope({
          keepers: [{ keeper_name: 'code-reviewer-sister', status: 'ok', turn: { lane: 'autonomous', started_at_unix: 100, owner_key: 'o' } }],
        }))
      }
      return quietPulseResponse(input, init)
    })
    vi.stubGlobal('fetch', mockFetch)

    // 1. Player session makes zero workspace fetches (D2 fail-closed)
    authSession.value = makePlayerSession()
    await loadPulseBundle('manual')
    expect(requestedUrls).toEqual([])

    // 2. Signed-in worker loads unified member routes (skips admin-only Query.runtimeMetrics);
    //    a scorecard that could not count its rejections renders "1건 · 일부 미확인"
    authSession.value = makeSignedInSession({ accountId: 'acc-1', role: 'worker' })
    resourceCache.clearAll()
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      const attn = view.container.querySelector('section[aria-label="주의할 일"]')
      expect(attn?.textContent).toContain('1건 · 일부 미확인')
      expect(attn?.textContent).toContain('provider 429')
      expect(attn?.querySelector('[data-attention-unchecked="true"]')).not.toBeNull()
    })
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'PulseDataKeepersQuery')).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/gate/keepers'))).toBe(false)
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'PulseDataShellQuery')).toBe(true)
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'PulseDataBoardPostsQuery')).toBe(true)
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'PulseDataKeeperCostsQuery')).toBe(true)
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'PulseDataWorldMemoryQuery')).toBe(true)
    expect(requestedUrls.some((u) => u.includes('/api/v1/memory/world'))).toBe(false)
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'RuntimeMetricsReadQuery')).toBe(false)
    // The operator accounts are an Admin read: a worker sends none and has
    // no Quotas line. Who runs a turn is on the first card for everyone.
    expect(requestedUrls.some(isRuntimeAccountsGqlUrl)).toBe(false)
    expect(requestedUrls.some((u) => isProviderUsageHistoryGqlUrl(u))).toBe(false)
    expect(view.container.querySelector('[data-testid="pulse-quotas-line"]')).toBeNull()
    await waitFor(() => {
      expect(view.container.querySelector('[data-kpi-id="active_keepers"] .pulse-kpi-value')?.textContent?.trim()).toBe('1 / 1')
      expect(view.getByTestId('pulse-group-running').textContent?.replace(/\s+/g, ' ').trim()).toBe('1명 중 1명 실행')
    })
  })

  it('says how many attention rows the closed queue leaves out, opens all of them, and closes again', async () => {
    const askedAt = Date.now() / 1000
    pendingApprovals.value = Array.from({ length: 13 }, (_, index) => heldCall({
      approvalId: `ap-${index}`,
      toolCallId: `tc-${index}`,
      question: `Run step ${index}?`,
      // Earlier index = asked longer ago = nearer the head of the queue.
      askedAt: askedAt - (600 - index * 10),
      timeoutSec: 3600,
    }))
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => quietPulseResponse(input, init)))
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

  // Pulse's own sources, and the lists the shell reads.
  const queueFetch = (own: {
    readonly pending?: readonly KeeperToolApprovalWaitFields[]
    readonly asks?: readonly unknown[]
    readonly scorecard?: Readonly<Record<string, unknown>>
    readonly shellStatus?: number
    readonly taskLoop?: Readonly<Record<string, unknown>>
  } = {}) =>
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      const operation = graphqlOperation(url, init)
      if (operation === 'PulseDataShellQuery') {
        if (own.shellStatus !== undefined) {
          return new Response(JSON.stringify({ error: 'shell unavailable' }), {
            status: own.shellStatus,
            headers: { 'Content-Type': 'application/json' },
          })
        }
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: null },
              scorecard24h: own.scorecard ?? NO_REJECTIONS,
              keeperDirectory: { configuredKeepers: 0, groups: [] },
            },
          },
        })
      }
      if (operation === 'KeeperToolApprovalsQuery') return json({ data: keeperToolApprovalsData(own.pending) })
      if (operation === 'KeeperAsksOpenQuery') {
        return json({ data: { keeperAsks: { __typename: 'KeeperAsksList', asks: own.asks ?? [] } } })
      }
      if (operation === 'pulseTaskLoopQuery' && own.taskLoop) {
        return json({ data: { taskLoop: own.taskLoop } })
      }
      return quietPulseResponse(input, init)
    })

  const heldGate = (id: string, phase: string, requestedAt: number) => ({
    id,
    keeper: 'sample-keeper',
    toolName: 'masc_git_push',
    phase,
    waitsForPerson: phase !== 'judging',
    waitingSec: null,
    requestedAt,
    workspaceId: 'default', pushedToOperator: null,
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
    // The Goals are in the store of this session, which would answer the next test too.
    onTestFinished(() => { bumpSessionEpoch() })
    await readAwaitingGoals(gqlAwaitingGoal('goal-1', { title: 'Ship the release', updatedAt: isoAt(nowSec - 3600) }))
    pendingVerifications.value = [
      submitted('stopped', { kind: 'stopped', cause: 'not_reviewed', detail: 'no evaluator runtime' }, (nowSec - 600) * 1000),
      // Under review: on the quick peek, not here.
      submitted('running', { kind: 'running', detail: null }, (nowSec - 8000) * 1000),
    ]
    // Asked a moment ago and lapses in five minutes: ahead of the Gate row that has sat for two hours.
    pendingApprovals.value = [heldCall({ askedAt: nowSec - 20 })]
    // Older than the Goal's last change: between the held calls and the Goal.
    pendingAsks.value = [openAsk({ askedAt: nowSec - 5400 })]
    vi.stubGlobal('fetch', queueFetch())
    const onNavigate = vi.fn()
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${vi.fn()} />`,
    )
    const rows = (): HTMLElement[] => [...view.container.querySelectorAll<HTMLElement>('.pulse-attn-row')]
    const text = (row: HTMLElement, selector: string): string => row.querySelector(selector)?.textContent?.trim() ?? ''

    await waitFor(() => expect(rows()).toHaveLength(5))
    expect(rows().map((row) => text(row, '.pulse-attn-title').replace(/\s*\(\d+\)$/, ''))).toEqual([
      '⚠ 도구 승인 요청 · bash',
      '⚠ 채널 Gate 승인 요청 · masc_git_push',
      'Keeper 질문',
      'Goal 완료 확인 · Ship the release',
      '검증이 판정 없이 멈춤 · Verify the fix',
    ])
    expect(rows().slice(1).map((row) => text(row, '.pulse-attn-detail'))).toEqual([
      'sample-keeper · 자동 판정 완료 · 운영자 판정이 필요합니다',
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
      .toBe('목록 밖: 판정 중인 채널 Gate 1건 · 판정을 기다리는 검증 1건 (「승인 · 질문」·「Task」에 있음)')
    expect(elsewherePill?.getAttribute('aria-label'))
      .toBe('목록 밖: 판정 중인 채널 Gate 1건 · 판정을 기다리는 검증 1건 (「승인 · 질문」·「Task」에 있음)')

    const go = (row: HTMLElement): void => {
      fireEvent.click([...row.querySelectorAll('button')].find((button) => button.textContent?.trim() === '이동')!)
    }
    for (const row of rows().slice(1)) go(row)
    expect(onNavigate.mock.calls.map(([route]) => route))
      .toEqual(['/work/inbox', inboxItemPath('keeper_ask', 'ask-1', 'sample-keeper'), '/work/inbox', '/work/tasks'])
  })

  it('opens a cause group that left the queue and came back closed, like any new group', async () => {
    const nowSec = Date.now() / 1000
    const stopped = [
      submitted('stopped-a', { kind: 'stopped', cause: 'not_reviewed', detail: 'no evaluator runtime' }, (nowSec - 600) * 1000),
      submitted('stopped-b', { kind: 'stopped', cause: 'not_reviewed', detail: 'no evaluator runtime' }, (nowSec - 900) * 1000),
    ]
    pendingVerifications.value = stopped
    vi.stubGlobal('fetch', queueFetch())
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const toggle = (): HTMLButtonElement | null =>
      view.container.querySelector<HTMLButtonElement>('.pulse-attn-cause .pulse-attn-actions button[aria-expanded]')
    await waitFor(() => expect(toggle()?.getAttribute('aria-expanded')).toBe('false'))
    fireEvent.click(toggle()!)
    expect(toggle()?.getAttribute('aria-expanded')).toBe('true')

    act(() => { pendingVerifications.value = [] })
    await waitFor(() => expect(toggle()).toBeNull())
    act(() => { pendingVerifications.value = stopped })
    await waitFor(() => expect(toggle()?.getAttribute('aria-expanded')).toBe('false'))

    // Down to one row, the group is a plain row; grouped again, it is new.
    fireEvent.click(toggle()!)
    act(() => { pendingVerifications.value = [stopped[0]!] })
    await waitFor(() => expect(toggle()).toBeNull())
    act(() => { pendingVerifications.value = stopped })
    await waitFor(() => expect(toggle()?.getAttribute('aria-expanded')).toBe('false'))
  })

  it('opens a group fail chip into its failed turns, reading only when opened, and forgets it when the chip goes', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const slot = Math.floor(nowSec / 1800) * 1800
    const windowStart = slot - 47 * 1800
    let failed = 2
    const failedTurnsReads: string[] = []
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    const others = queueFetch()
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
          keepers: [{
            name: 'alpha', phase: 'idle', health: 'healthy', attention: { state: 'clear' },
            recent_turns: {
              known_since: windowStart,
              // Outcomes and causes count the same turns.
              slots: [{ starts_at: slot, ok: 1, rested: 0, failed, scheduled: 0, reacted: 0, chat: 0, own: 0, unknown: 1 + failed }],
            },
          }],
        }))
      }
      if (graphqlOperation(url, init) === 'pulseFailedTurnsQuery') {
        failedTurnsReads.push(url)
        return json({ data: { keeperFailedTurns: {
          windowStart, turns: [], unreadableRows: 0, failedRowsWithoutCause: 0, pulseFailedTurns: failed,
          knownSince: [{ keeper: 'alpha', knownSince: windowStart }], hiddenKeepers: 0,
        } } })
      }
      return others(input, init)
    }))
    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const chip = (): HTMLButtonElement | null =>
      view.container.querySelector<HTMLButtonElement>('[data-testid="pulse-failed-turns-chip"]')
    const panel = (): HTMLElement | null => view.container.querySelector<HTMLElement>('[data-testid="pulse-failed-turns"]')

    await waitFor(() => expect(chip()).not.toBeNull())
    expect(chip()!.getAttribute('aria-expanded')).toBe('false')
    expect(chip()!.getAttribute('aria-label')).toMatch(/ 실패 턴 2$/)
    expect(failedTurnsReads).toHaveLength(0)

    fireEvent.click(chip()!)
    await waitFor(() => {
      expect(view.container.querySelector('[data-testid="pulse-failed-turns-note"]')?.textContent).toBe('기록 없는 실패 2')
    })
    expect(chip()!.getAttribute('aria-controls')).toBe(panel()?.id)
    expect(failedTurnsReads).toHaveLength(1)

    // The chip goes and comes back: closed, and nothing is read for it.
    failed = 0
    act(() => { observer.rereadMountedViews() })
    await waitFor(() => expect(chip()).toBeNull())
    const readsBefore = failedTurnsReads.length
    failed = 3
    act(() => { observer.rereadMountedViews() })
    await waitFor(() => expect(chip()).not.toBeNull())
    expect(chip()!.getAttribute('aria-expanded')).toBe('false')
    expect(panel()).toBeNull()
    expect(failedTurnsReads).toHaveLength(readsBefore)
  })

  it('lists the rejections nobody has answered as one row that opens their filter in Work', async () => {
    const oldest = new Date(Date.now() - 2 * 3600 * 1000).toISOString()
    vi.stubGlobal('fetch', queueFetch({
      scorecard: {
        ...NO_REJECTIONS,
        unansweredRejections: 2,
        oldestUnansweredRejectionAt: oldest,
      },
    }))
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
    const pill = [...view.container.querySelectorAll<HTMLElement>('[aria-label="주의할 일"] .pulse-pill')]
      .find((each) => each.textContent?.trim() === '1건')
    expect(pill?.getAttribute('data-tone')).toBe('info')
    expect(row?.querySelector('[data-testid="pulse-attn-age"]')?.textContent?.trim()).toBe('2h')
    row?.querySelector<HTMLButtonElement>('.btn-primary')?.click()
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks?view=rejected')
  })

  it('does not call the queue empty when the scorecard names no count of unanswered rejections', async () => {
    vi.stubGlobal('fetch', queueFetch({ scorecard: { ...NO_REJECTIONS, unansweredRejections: null } }))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() =>
      expect(view.container.querySelector('[data-attention-unchecked="true"]')?.textContent ?? '')
        .toContain('답 없는 반려 (미확인)'))
    expect(view.container.querySelector('.pulse-attn-list')).toBeNull()
    expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).toBeNull()
  })

  it('shows the verification loop of the period chosen on its card', async () => {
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
    const loopWindows = () => mockFetch.mock.calls
      .map(([input]) => String(input))
      .filter((url) => graphqlOperation(url) === 'pulseTaskLoopQuery')
      .map((url) => JSON.parse(new URL(url, 'http://localhost').searchParams.get('variables') ?? '{}'))
    expect(loopWindows()).toEqual([{ window: 'DAY' }])
    fireEvent.click(card()!.querySelector('button:not([role="radio"])')!)
    expect(onNavigate).toHaveBeenCalledWith('/work/tasks?view=rejected')
    fireEvent.click(card()!.querySelectorAll('[role="radio"]')[1]!)
    await waitFor(() => expect(loopWindows()).toEqual([{ window: 'DAY' }, { window: 'WEEK' }]))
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

    act(() => { pendingGateApprovals.value = [heldGate('gate-1', 'blocked', Date.now() / 1000 - 30)] })
    await waitFor(() => expect(titles()).toEqual(['⚠ 채널 Gate 승인 요청 · masc_git_push']))
    expect(empty()).toBeNull()

    // A row Auto Judge is deciding is not in the list, and the queue says one is elsewhere.
    act(() => { pendingGateApprovals.value = [heldGate('gate-1', 'judging', Date.now() / 1000 - 30)] })
    await waitFor(() => expect(titles()).toEqual([]))
    const gateElsewhere = view.container.querySelector('[data-attention-elsewhere="true"]')
    expect(gateElsewhere?.textContent?.trim()).toBe('판정 대기 1건')
    expect(gateElsewhere?.getAttribute('title'))
      .toBe('목록 밖: 판정 중인 채널 Gate 1건 (「승인 · 질문」·「Task」에 있음)')

    act(() => { pendingGateApprovals.value = [] })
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
    expect(unchecked()).not.toContain('채널 Gate')
    expect(alerts()).toContain('Goal 확인 조회 실패: HTTP 503')
    expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).toBeNull()

    // The read came back without that queue: now it is unchecked.
    act(() => { hitlLoading.value = false })
    await waitFor(() => expect(unchecked()).toContain('채널 Gate (조회 대기)'))
    expect(view.container.querySelector('.pulse-attn-list')).toBeNull()
    expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).toBeNull()

    // Once the shell has read them all, the queue shows a concise empty message.
    act(() => { hitlSourceStatus.value = SHELL_SOURCES_READ })
    await waitFor(() =>
      expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')?.textContent)
        .toBe('처리가 필요한 대기 항목이 없습니다.'))
  })

  it('reads none of the shell lists on screen, reads all of them again from its refresh button, and lists what came', async () => {
    hitlSourceStatus.value = { ...SHELL_SOURCES_READ, gate: { kind: 'failed', message: 'HTTP 503' } }
    const nowSec = Date.now() / 1000
    const question = (questionId: string, prompt: string) => ({
      questionId, header: questionId, prompt, mode: 'SINGLE', freeText: { allowed: true, hint: null }, choices: [],
    })
    const fetchMock = queueFetch({
      pending: [{
        approvalId: 'ap-1', keeperName: 'sample-keeper', toolCallId: 'tc-1', tool: 'bash',
        question: 'Run the step?', askedAt: nowSec - 20, timeoutSec: 300,
      }],
      asks: [{
        id: btoa('KeeperAsk:sample-keeper/ask-1'),
        askId: 'ask-1',
        keeperName: 'sample-keeper',
        pushedToOperator: null,
        askedAt: nowSec - 60,
        context: null,
        returnsTo: 'KEEPER',
        questions: [question('q1', 'Which branch?'), question('q2', 'Which tag?')],
        resolution: { __typename: 'KeeperAskOpen', open: true },
      }],
    })
    vi.stubGlobal('fetch', fetchMock)
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const alerts = (): string =>
      [...view.container.querySelectorAll('[role="alert"]')].map((alert) => alert.textContent ?? '').join('\n')
    const shellReads = [
      'KeeperToolApprovalsQuery', 'KeeperAsksOpenQuery', '/api/v1/lane-addons/asks', 'DashboardGateQueueQuery',
      'InboxGoalsQuery', 'ShellVerificationRequestsQuery',
    ]
    const asked = (): readonly number[] =>
      shellReads.map((name) => fetchMock.mock.calls.filter(([input]) => String(input).includes(name)).length)
    const titles = (): string[] =>
      [...view.container.querySelectorAll('.pulse-attn-row .pulse-attn-title')].map((el) => el.textContent?.trim() ?? '')
    await waitFor(() => expect(alerts()).toContain('채널 Gate 조회 실패: HTTP 503'))
    // Coming on screen reads Pulse's own sources and leaves the shell's alone.
    expect(asked()).toEqual([0, 0, 0, 0, 0, 0])
    expect(titles()).toEqual([])

    // Every Pulse source answered. The list that failed is one the shell reads.
    fireEvent.click(await view.findByRole('button', { name: '다시 읽기' }))
    await waitFor(() => expect(titles()).toEqual(['⚠ 도구 승인 요청 · bash', 'Keeper 질문 (2)']))
    expect(asked()).toEqual([1, 1, 1, 1, 1, 1])
    // The held call says when it lapses.
    expect(view.container.querySelectorAll('[data-testid="pulse-attn-expiry"]')).toHaveLength(1)
    await waitFor(() => expect(alerts()).not.toContain('채널 Gate 조회 실패'))
  })

  it.each(['shell', 'worldMemory', 'candle', 'taskLoop'] as const)(
    'offers a replacement read when only the retained %s value stays stale',
    async source => {
      vi.stubGlobal('fetch', queueFetch())
      const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      const loopKey = taskLoopReadOf(timeWindow.value).key
      const key = source === 'taskLoop' ? loopKey : PULSE_CACHE_KEYS[source]
      await waitFor(() => {
        expect(Object.values(readPulseBundle()).some(row => row.kind === 'loading')).toBe(false)
        expect(resourceCache.peek(loopKey)).toMatchObject({ kind: 'value', stale: false })
        expect(resourceCache.peek(key)).toMatchObject({ kind: 'value', stale: false })
      })
      const previous = resourceCache.peek(key)
      if (previous?.kind !== 'value') throw new Error('expected the initial Pulse read')
      const button = () => view.queryByTestId('read-again')
      expect(button()).toBeNull()
      let release!: () => void
      const held = new Promise<void>(resolve => { release = resolve })
      const cancelled = vi.fn()
      const reread = async (signal: AbortSignal) => {
        signal.addEventListener('abort', cancelled, { once: true })
        await held
        return ok(previous.data)
      }
      let pending: Promise<unknown> | undefined
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      try {
        act(() => {
          resourceCache.invalidateKey(key)
          pending = resourceCache.fetch(key, reread, { reason: 'sse' })
        })
        expect(resourceCache.peek(key)).toMatchObject({ kind: 'value', stale: true })
        act(() => { vi.advanceTimersByTime(READ_LATE_AFTER_MS - 1) })
        expect(button()).toBeNull()
        act(() => { vi.advanceTimersByTime(1) })
        const replace = view.getByRole('button', { name: '다시 읽기' })
        await act(async () => {
          fireEvent.click(replace)
          await vi.advanceTimersByTimeAsync(REFRESH_MIN_BUSY_MS)
        })
        expect(cancelled).toHaveBeenCalledOnce()
      } finally {
        vi.useRealTimers()
        await act(async () => { release(); await pending })
      }
      await waitFor(() => expect(resourceCache.peek(key)).toMatchObject({ kind: 'value', stale: false }))
      await waitFor(() => expect(button()).toBeNull())
    },
  )

  it('starts the delay again when switching between two retained task loop windows', async () => {
    vi.stubGlobal('fetch', queueFetch())
    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const day = taskLoopReadOf('24h')
    const week = taskLoopReadOf('7d')
    await act(async () => { await week.refresh('manual') })
    await waitFor(() => {
      expect(Object.values(readPulseBundle()).some(row => row.kind === 'loading')).toBe(false)
      for (const { key } of [day, week]) expect(resourceCache.peek(key)).toMatchObject({ kind: 'value', stale: false })
    })
    const button = () => view.queryByTestId('read-again')
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    const requests: Promise<unknown>[] = []
    const hold = (key: string) => {
      const previous = resourceCache.peek(key)
      if (previous?.kind !== 'value') throw new Error('expected a retained window')
      resourceCache.invalidateKey(key)
      requests.push(resourceCache.fetch(key, async () => {
        await held
        return ok(previous.data)
      }, { reason: 'sse' }))
    }
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      act(() => { hold(day.key) })
      act(() => { vi.advanceTimersByTime(READ_LATE_AFTER_MS - 1) })
      expect(button()).toBeNull()
      act(() => { hold(week.key); setTimeWindow('7d') })
      for (const { key } of [day, week]) expect(resourceCache.peek(key)).toMatchObject({ kind: 'value', stale: true })
      act(() => { vi.advanceTimersByTime(READ_LATE_AFTER_MS - 1) })
      expect(button()).toBeNull()
      act(() => { vi.advanceTimersByTime(1) })
      expect(button()).not.toBeNull()
    } finally {
      vi.useRealTimers()
      await act(async () => { release(); await Promise.all(requests); setTimeWindow('24h') })
    }
    await waitFor(() => expect(button()).toBeNull())
  })

  it('marks the queue late once a re-read of the shell lists has been out for a while, and not while the first is', async () => {
    vi.stubGlobal('fetch', queueFetch())
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    const late = (): string | undefined =>
      [...view.container.querySelectorAll<HTMLElement>('[aria-label="주의할 일"] .pulse-pill')]
        .find((pill) => pill.textContent?.trim() === '지연됨')?.dataset.stale
    await waitFor(() => expect(view.container.querySelector('[data-testid="pulse-attn-empty"]')).not.toBeNull())
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      act(() => { hitlLoading.value = true })
      act(() => { vi.advanceTimersByTime(READ_LATE_AFTER_MS - 1) })
      expect(late()).toBe('false')
      expect(view.queryByTestId('read-again')).toBeNull()
      act(() => { vi.advanceTimersByTime(1) })
      expect(late()).toBe('true')
      expect(view.queryByTestId('read-again')).not.toBeNull()
      act(() => { hitlLoading.value = false })
      expect(late()).toBe('false')
      expect(view.queryByTestId('read-again')).toBeNull()

      act(() => {
        hitlSourceStatus.value = { ...SHELL_SOURCES_READ, approvals: { kind: 'unread' } }
        hitlLoading.value = true
      })
      act(() => { vi.advanceTimersByTime(READ_LATE_AFTER_MS) })
      expect(late()).toBe('false')
    } finally {
      vi.useRealTimers()
    }
  })

  // The server refuses both Admin reads with 403; the whoami the transport
  // sends on a 403 answers with `whoamiRole` for the same account.
  const refusedAccountsFetch = (whoamiRole: 'admin' | 'worker') => vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
    if (url.includes('/api/v1/auth/whoami')) {
      return json({ principal: { kind: 'human', id: 'acct-admin-1' }, role: whoamiRole })
    }
    if (isRuntimeAccountsGqlUrl(url)) {
      return json(runtimeAccountsForbiddenGqlBody(ACCOUNTS_REFUSAL))
    }
    return quietPulseResponse(input, init)
  })

  it('shows a 403 to an Admin session as a failed accounts read while the role re-check keeps Admin', async () => {
    const fetchMock = refusedAccountsFetch('admin')
    vi.stubGlobal('fetch', fetchMock)
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      const usable = view.container.querySelector('[data-testid="pulse-quotas-line"] [data-part="usable_accounts"]')
      expect(usable?.textContent).toContain('오류')
      expect(usable?.getAttribute('title')).toContain(ACCOUNTS_REFUSAL)
      expect(fetchMock.mock.calls.some(([input]) => String(input).includes('/api/v1/auth/whoami'))).toBe(true)
    })
    expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'admin' })
  })

  it('takes the Quotas line away when the role re-check after a 403 finds the session lost Admin', async () => {
    vi.stubGlobal('fetch', refusedAccountsFetch('worker'))
    const view = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`,
    )
    await waitFor(() => {
      expect(authSession.value).toMatchObject({ kind: 'signed_in', role: 'worker' })
      expect(view.container.querySelector('[data-testid="pulse-quotas-line"]')).toBeNull()
    })
    expect(view.container.textContent).not.toContain(ACCOUNTS_REFUSAL)
  })

  it('surfaces World Memory / Candle errors with alert role without claiming empty keepers on fleet failure', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-pulse-err', role: 'admin' })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (
        (graphqlOperation(url, init) === 'PulseDataWorldMemoryQuery')
        || isPulseCandleLedgerRead(input)
        || isKeepersRosterGqlUrl(url)
      ) {
        return new Response(JSON.stringify({ error: 'backend timeout' }), {
          status: 503,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return quietPulseResponse(input, init)
    }))

    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      const alerts = [...view.container.querySelectorAll('[role="alert"]')].map((el) => el.textContent ?? '')
      expect(alerts.some((t) => t.includes('플릿 조회 실패'))).toBe(true)
      expect(alerts.some((t) => t.includes('공유 기억 조회 실패'))).toBe(true)
      expect(alerts.some((t) => t.includes('Candle 조회 실패'))).toBe(true)
    })
    expect(view.container.textContent).not.toContain('등록된 Keeper 없음')
  })

  it('populates the shared runtime:metrics:24h cache and World Memory card from GraphQL queries and surfaces GraphQL errors', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-pulse-gql', role: 'admin' })
    const requestedUrls: string[] = []
    let mode: 'ready' | 'unavailable_and_error' = 'ready'
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      const operation = graphqlOperation(url, init)
      if (operation === 'RuntimeMetricsReadQuery') {
        if (mode === 'unavailable_and_error') {
          return json({
            data: {
              runtimeMetrics: {
                __typename: 'RuntimeMetricsUnavailable',
                cause: 'DIRECTORY_UNAVAILABLE',
              },
            },
          })
        }
        return json({
          data: {
            runtimeMetrics: {
              __typename: 'RuntimeMetricsReady',
              observedAt: 1_795_200_100,
              windowMinutes: 1440,
              bucketMinutes: 60,
              attributedEntries: 15,
              attributedReadings: 14,
              unattributedEntries: 1,
              runtimes: [{
                runtimeId: 'anthropic.claude',
                entryCount: 15,
                readingCount: 14,
                errorCount: 2,
                totalInputTokens: 25_000,
                totalOutputTokens: 5_000,
                cachedInput: { inputTokens: 20_000, cacheReadTokens: 12_000, sampleCount: 10 },
                p50LatencyMs: 620,
                p95LatencyMs: 1450,
                buckets: [{
                  tsStart: 1_795_196_400,
                  entryCount: 5,
                  errorCount: 1,
                  totalCostUsd: 4.25,
                  inputTokens: 8_000,
                  outputTokens: 1_500,
                  cacheReadTokens: 4_000,
                  cachedInput: { inputTokens: 6_000, cacheReadTokens: 4_000, sampleCount: 4 },
                }],
              }],
            },
          },
        })
      }
      if (operation === 'PulseDataWorldMemoryQuery') {
        if (mode === 'unavailable_and_error') {
          return json({
            data: null,
            errors: [{ message: 'world memory db unreadable' }],
          })
        }
        return json({
          data: {
            worldMemory: {
              state: 'AVAILABLE',
              digest: { wikiCount: 9 },
              claims: [{ claimId: 'c1' }, { claimId: 'c2' }, { claimId: 'c3' }],
              edges: [{ kind: 'REFINES' }, { kind: 'CONTRADICTS' }, { kind: 'SUPERSEDES' }],
            },
          },
        })
      }
      return quietPulseResponse(input, init)
    }))

    await loadPulseBundle('manual')
    expect(requestedUrls.some((u) => u.includes('/api/v1/memory/world'))).toBe(false)
    const bundle = readPulseBundle()
    expect(bundle.runtimeMetrics24h).toMatchObject({
      kind: 'value',
      data: {
        state: 'ready',
        windowMinutes: 1440,
        bucketMinutes: 60,
        observedAt: 1_795_200_100,
        attributedEntries: 15,
        attributedReadings: 14,
        unattributedEntries: 1,
        runtimes: [{
          runtime_id: 'anthropic.claude',
          entry_count: 15,
          reading_count: 14,
          error_count: 2,
          total_input_tokens: 25_000,
          total_output_tokens: 5_000,
          cached_input: { input_tokens: 20_000, cache_read_tokens: 12_000, sample_count: 10 },
          p50_latency_ms: 620,
          p95_latency_ms: 1450,
          buckets: [{
            ts_start: 1_795_196_400,
            entry_count: 5,
            error_count: 1,
            total_cost_usd: 4.25,
            input_tokens: 8_000,
            output_tokens: 1_500,
            cache_read_tokens: 4_000,
            cached_input: { input_tokens: 6_000, cache_read_tokens: 4_000, sample_count: 4 },
          }],
        }],
      },
    })
    expect(bundle.worldMemory).toMatchObject({ kind: 'value', data: { claims: 3, conflicts: 1, wikiPages: 9 } })

    mode = 'unavailable_and_error'
    resourceCache.clearAll()
    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      const next = readPulseBundle()
      expect(next.runtimeMetrics24h).toMatchObject({
        kind: 'value',
        data: { state: 'unavailable', reason: 'directory_unavailable' },
      })
      const alerts = [...view.container.querySelectorAll('[role="alert"]')].map((el) => el.textContent ?? '')
      expect(alerts.some((t) => t.includes('공유 기억 조회 실패') && t.includes('world memory db unreadable'))).toBe(true)
    })
  })

  it('counts only a shared memory the server says is there, and no Wiki pages before the first briefing', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-pulse-memory', role: 'worker' })
    let worldMemory: PulseDataWorldMemoryQuery$data['worldMemory'] = { state: 'MISSING', digest: null, claims: [], edges: [] }
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      graphqlOperation(String(input), init) === 'PulseDataWorldMemoryQuery'
        ? Response.json({ data: { worldMemory } })
        : quietPulseResponse(input, init)))
    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    // The card is drawn anew when the Candle beside it arrives.
    const card = () => within(view.getByRole('region', { name: resolveCopy(NAV_SUBTAB_COPY.memory) }))
    await waitFor(() => card().getByText('없음'))
    expect(card().queryByText('0')).toBeNull()

    worldMemory = { state: 'AVAILABLE', digest: null, claims: [{ claimId: 'c1' }], edges: [] }
    await act(async () => { await loadPulseBundle('manual') })
    const counted = (name: string) => card().getByText(name).nextElementSibling?.textContent?.trim()
    expect(['주장', '충돌', 'Wiki 페이지'].map(counted)).toEqual(['1', '0', '없음'])

    // A later server may name a state this screen does not know.
    worldMemory = { ...worldMemory, state: '%future added value' }
    await act(async () => { await loadPulseBundle('manual') })
    card().getByRole('alert')
    expect(card().queryByText('주장')).toBeNull()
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
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'pulseTaskLoopQuery') {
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
      return quietPulseResponse(input, init)
    }))

    try {
      const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      await waitFor(() => {
        expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
          .toBe('승인 2 · 반려 0 (반려 0%)')
      })
      expect(taskLoopCalls).toBe(1)

      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      const synced = vi.spyOn(observer, 'markViewSynced')
      await act(async () => {
        emitObserverFrame({ id: 'b1', event: 'board', data: { topic: 'board' }, raw: '{}' })
        emitObserverFrame({ id: 'k1', event: 'keeper_turn', data: { topic: 'keeper_turn' }, raw: '{}' })
        emitObserverFrame({ id: 'c1', event: 'candle', data: { topic: 'candle' }, raw: '{}' })
        await vi.advanceTimersByTimeAsync(PULSE_NOTICE_DELAY_MS)
      })
      // A refresh actually ran, without reading Task Loop.
      expect(synced).toHaveBeenCalled()
      expect(taskLoopCalls).toBe(1)

      await act(async () => {
        emitObserverFrame({ id: 't1', event: 'task', data: { topic: 'task' }, raw: '{}' })
        await vi.advanceTimersByTimeAsync(PULSE_NOTICE_DELAY_MS)
      })
      expect(taskLoopCalls).toBe(2)
      expect(view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent)
        .toBe('승인 7 · 반려 0 (반려 0%)')
    } finally {
      vi.useRealTimers()
      spy.mockRestore()
    }
  })

  it('reads taskLoop again when the stream comes back, not when it drops, and the button that reads again ends only when that read does', async () => {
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
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'pulseTaskLoopQuery') {
        taskLoopCalls += 1
        if (taskLoopCalls === 3) return Response.json({ error: 'source temporarily unavailable' }, { status: 503 })
        // The fourth read is the button's: it stays out until released.
        if (taskLoopCalls === 4) return new Promise<Response>((resolve) => { resolveManualRead = resolve })
        return json({ data: { taskLoop: taskLoopOf(taskLoopCalls + 1) } })
      }
      return quietPulseResponse(input, init)
    }))

    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const verdicts = () => view.container.querySelector('[data-loop-row="verdicts"] .pulse-kv-v')?.textContent
    await waitFor(() => expect(verdicts()).toBe('승인 2 · 반려 0 (반려 0%)'))
    expect(taskLoopCalls).toBe(1)

    const streamComesBack = () => act(() => {
      for (const listener of resyncListeners) listener('observer_eof')
      for (const listener of reconnectListeners) listener()
    })
    streamComesBack()
    await waitFor(() => expect(verdicts()).toBe('승인 3 · 반려 0 (반려 0%)'))
    expect(taskLoopCalls).toBe(2)

    // The card alone could not be read, and the button in the header reads it
    // too. It says so until that read ends: the rest of the screen answers well
    // within the time the label stays up.
    streamComesBack()
    const refreshButton = await view.findByRole('button', { name: '다시 읽기' })
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => {
        fireEvent.click(refreshButton)
        await vi.advanceTimersByTimeAsync(REFRESH_MIN_BUSY_MS)
      })
      expect(taskLoopCalls).toBe(4)
      expect(refreshButton.textContent?.trim()).toBe(REFRESH_BUSY_LABEL)
    } finally {
      vi.useRealTimers()
    }
    await act(async () => { resolveManualRead(json({ data: { taskLoop: taskLoopOf(9) } })) })
    await waitFor(() => expect(verdicts()).toBe('승인 9 · 반려 0 (반려 0%)'))
    await waitFor(() => expect(refreshButton.isConnected).toBe(false))
  })

  it('loads the shell and the Board posts via GraphQL without calling legacy REST routes', async () => {
    authSession.value = makeSignedInSession({ accountId: 'acc-pulse-b2', role: 'admin' })
    const requestedUrls: string[] = []
    let boardDown = false
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      requestedUrls.push(url)
      const json = (data: unknown, status = 200) =>
        new Response(JSON.stringify(data), { status, headers: { 'Content-Type': 'application/json' } })
      const operation = graphqlOperation(url, init)
      if (operation === 'PulseDataShellQuery') {
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: '0.12.0' },
              scorecard24h: {
                tasksDone24h: 3,
                tasksAwaitingVerification: 1,
                tasksInProgress: 2,
                unansweredRejections: 1,
                oldestUnansweredRejectionAt: '2026-12-06T20:00:00Z',
                turns24h: 88,
                turns24hCoverage: completeCoverage(88),
                verificationsPassed24h: 5,
                verificationsRejected24h: 1,
              },
              keeperDirectory: { configuredKeepers: 2, groups: [{ group: 'Core', keeperCount: 2, keepers: ['alpha', 'beta'] }] },
            },
          },
        })
      }
      if (operation === 'PulseDataBoardPostsQuery') {
        if (boardDown) return json({ error: 'board temporarily unavailable' }, 503)
        return json({
          data: {
            boardPosts: {
              edges: [{ node: {
                id: btoa('BoardPost:post-succ-1'),
                postId: 'post-succ-1',
                title: 'Succession handoff',
                author: 'alpha',
                audience: { __typename: 'BoardAudienceTargets', targets: ['beta'] },
                replyCount: 4,
                predecessorCount: 1,
              } }],
              unreadableSources: ['COMMENTS'],
            },
          },
        })
      }
      return quietPulseResponse(input, init)
    }))

    await loadPulseBundle('manual')
    expect(requestedUrls.some((u) => u.includes('/api/v1/keepers/asks'))).toBe(false)
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'PulseDataShellQuery')).toBe(true)
    expect(requestedUrls.some((u) => graphqlOperation(u) === 'PulseDataBoardPostsQuery')).toBe(true)

    const bundle = readPulseBundle()
    expect(bundle.shell).toMatchObject({
      kind: 'value',
      data: {
        project: 'masc',
        version: '0.12.0',
        configured_keepers: 2,
        scorecard: { tasks_done_24h: 3, unanswered_rejections: 1, oldest_unanswered_rejection_at: '2026-12-06T20:00:00Z', turns_24h: 88 },
        groups: [{ group: 'Core', keeper_count: 2, keepers: ['alpha', 'beta'] }],
      },
    })
    expect(bundle.board).toMatchObject({
      kind: 'value',
      data: {
        posts: [{
          postId: 'post-succ-1',
          author: 'alpha',
          audience: { __typename: 'BoardAudienceTargets', targets: ['beta'] },
          replyCount: 4,
          predecessorCount: 1,
        }],
        unread: unreadBoardNote(['COMMENTS']),
      },
    })

    // Retryable 503 on board retains last posts.
    boardDown = true
    await loadPulseBundle('manual')
    const afterFailure = readPulseBundle()
    expect(afterFailure.board).toMatchObject({ kind: 'value', stale: true, refreshError: { status: 503 } })
  })

  it('shows the attention summary bar only when items wait, jumps to the queue, and folds raw diagnostics with formatted timestamps', async () => {
    const nowSec = Math.floor(Date.now() / 1000)
    const lastFailureUnix = nowSec - 180
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'PulseDataShellQuery') {
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: '0.12.0' },
              scorecard24h: {
                tasksDone24h: 0,
                tasksAwaitingVerification: 0,
                tasksInProgress: 0,
                unansweredRejections: 0,
                oldestUnansweredRejectionAt: null,
                turns24h: 0,
                turns24hCoverage: completeCoverage(0),
                verificationsPassed24h: 0,
                verificationsRejected24h: 0,
              },
              keeperDirectory: { configuredKeepers: 1, groups: [] },
            },
          },
        })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
          keepers: [
            {
              name: 'failing-alpha',
              status: 'running',
              phase: 'running',
              health: 'failing',
              attention: { state: 'blocked', summary: 'Quota reached' },
              paused: false,
              keepalive_running: true,
              runtime_id: 'openai',
              runtime_blocker_summary: 'Quota reached',
              runtime_blocker_signature: 'sig-quota-429',
              next_action: 'switch_provider',
              runtime_lane_observation: {
                evidence: {
                  failures: [
                    {
                      runtime_id: 'openai',
                      attempt: 1,
                      dispatch: 'dispatched',
                      failure: { cause: { kind: 'provider_rate_limited', provider: 'openai', detail: 'HTTP 429 retry-after 60' } },
                      summary: 'Provider rate limit hit',
                    },
                  ],
                  terminal: { kind: 'not_observed' },
                },
              },
              last_failure: { cause: 'provider', at_unix: lastFailureUnix },
            },
          ],
        }))
      }
      return quietPulseResponse(input, init)
    }))

    const onNavigate = vi.fn()
    const onInspect = vi.fn()
    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${onInspect} />`)

    await waitFor(() => {
      expect(view.getByTestId('pulse-attn-summary')).toBeTruthy()
      expect(view.getByTestId('pulse-attn-summary').textContent).toContain('조치 필요 항목 1건이 대기 중입니다.')
    })

    const summary = view.getByTestId('pulse-attn-summary')
    expect(summary.textContent).toContain('긴급 1건')

    const queueCard = view.container.querySelector<HTMLElement>('#pulse-attention-queue')!
    const scrollSpy = vi.fn()
    queueCard.scrollIntoView = scrollSpy
    fireEvent.click(view.getByRole('button', { name: '주의할 일 보기' }))
    expect(scrollSpy).toHaveBeenCalledTimes(1)
    expect(document.activeElement).toBe(queueCard)

    const summaryButtons = summary.querySelectorAll('button')
    fireEvent.click(summaryButtons[1]!)
    expect(onNavigate).toHaveBeenCalledWith(ROUTE.workInbox)

    fireEvent.click(view.getAllByRole('button', { name: '미리보기' })[0]!)
    const inspectArg = onInspect.mock.calls[0]![0] as { render: () => unknown }
    const detail = render(html`<div>${inspectArg.render()}</div>`)
    const rawDiag = detail.getByTestId('pulse-raw-diagnostics')
    expect(rawDiag.tagName).toBe('DETAILS')
    expect(rawDiag.hasAttribute('open')).toBe(false)
    expect(rawDiag.textContent).toContain('sig-quota-429')
    expect(rawDiag.textContent).toContain('kind:provider_rate_limited')
    expect(rawDiag.textContent).toContain('provider:openai')
    expect(rawDiag.textContent).toContain('HTTP 429 retry-after 60')

    const primaryText = detail.container.textContent?.replace(rawDiag.textContent ?? '', '') ?? ''
    expect(primaryText).toContain('Quota reached')
    expect(primaryText).toContain('switch_provider')
    expect(primaryText).not.toContain(`(@${lastFailureUnix})`)
    expect(primaryText).not.toContain('kind:provider_rate_limited')
    expect(primaryText).not.toContain('sig-quota-429')
    const timeEl = detail.container.querySelector(`[title*="@${lastFailureUnix}"]`)
    expect(timeEl).not.toBeNull()
    expect(timeEl!.textContent).toMatch(/분 전|초 전/)
    detail.unmount()
  })

  it('hides the attention summary bar when zero attention items are pending', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'PulseDataShellQuery') {
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: '0.12.0' },
              scorecard24h: {
                tasksDone24h: 0,
                tasksAwaitingVerification: 0,
                tasksInProgress: 0,
                unansweredRejections: 0,
                oldestUnansweredRejectionAt: null,
                turns24h: 0,
                turns24hCoverage: completeCoverage(0),
                verificationsPassed24h: 0,
                verificationsRejected24h: 0,
              },
              keeperDirectory: { configuredKeepers: 1, groups: [] },
            },
          },
        })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
          keepers: [
            {
              name: 'healthy-alpha',
              status: 'running',
              phase: 'idle',
              health: 'healthy',
              attention: { state: 'clear' },
              paused: false,
              keepalive_running: true,
              runtime_id: 'openai',
            },
          ],
        }))
      }
      return quietPulseResponse(input, init)
    }))

    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(view.getByTestId('pulse-attn-empty')).toBeTruthy()
    })
    expect(view.queryByTestId('pulse-attn-summary')).toBeNull()
  })

  it('exposes full title tooltips on truncated fleet keeper names and handoff post titles', async () => {
    const longKeeperName = 'very-long-fleet-keeper-name-for-ellipsis-tooltip-verification'
    const longHandoffTitle = 'Long handoff post title that truncates with ellipsis in the Pulse handoff strip'
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      const operation = graphqlOperation(url, init)
      if (operation === 'PulseDataShellQuery') {
        return json({
          data: {
            dashboardShell: {
              generatedAt: '2026-12-07T00:00:00Z',
              status: { project: 'masc', version: '0.12.0' },
              scorecard24h: { ...NO_REJECTIONS, turns24h: 1, turns24hCoverage: completeCoverage(1) },
              keeperDirectory: {
                configuredKeepers: 1,
                groups: [{ group: 'Ops', keeperCount: 1, keepers: [longKeeperName] }],
              },
            },
          },
        })
      }
      if (isKeepersRosterGqlUrl(url)) {
        return json(makeKeepersRosterGqlEnvelope({
          keepers: [{
            name: longKeeperName,
            status: 'running',
            phase: 'idle',
            health: 'healthy',
            attention: { state: 'clear' },
            paused: false,
            keepalive_running: true,
            runtime_id: 'openai',
          }],
        }))
      }
      if (operation === 'PulseDataBoardPostsQuery') {
        return json({
          data: {
            boardPosts: {
              edges: [{
                node: {
                  id: btoa('BoardPost:b-long'),
                  postId: 'b-long',
                  title: longHandoffTitle,
                  author: longKeeperName,
                  audience: { __typename: 'BoardAudienceTargets', targets: ['e-masc-the-leader'] },
                  replyCount: 1,
                  predecessorCount: 0,
                },
              }],
              unreadableSources: [],
            },
          },
        })
      }
      return quietPulseResponse(input, init)
    }))

    const view = render(html`<${PulseWorkspace} subroute="" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      const keeperNameEl = view.container.querySelector<HTMLElement>('.pulse-keeper-tile-name')
      const handoffTitleEl = view.container.querySelector<HTMLElement>('.pulse-handoff-title')
      expect(keeperNameEl?.getAttribute('title')).toBe(longKeeperName)
      expect(keeperNameEl?.textContent).toBe(longKeeperName)
      expect(handoffTitleEl?.getAttribute('title')).toBe(longHandoffTitle)
      expect(handoffTitleEl?.textContent).toBe(longHandoffTitle)
    })
  })
})
