import { decodeDashboardShellGroups } from '../../api/dashboard-shell-groups'
/**
 * Pulse Workspace — Epoch-fenced, ResourceCache-backed data loaders.
 *
 * Respects all 3 wire envelopes from #36:
 * - V2Envelope (`apiGetV2`): `/api/v1/memory/world`, `/api/v1/candle/ledger`
 * - Relay GraphQL (`fetchRelayQuery`): `Query.goals` (`PulseGoalsQuery`),
 *   `Query.taskLoop` (`pulseTaskLoopQuery`)
 * - Flat JSON (`apiGet`): `/api/v1/dashboard/shell`, `/api/v1/gate/keepers`,
 *   `/api/v1/dashboard/keeper-costs`, `/api/v1/dashboard/provider-usage-history`,
 *   `/api/v1/keepers/tool-approvals`, `/api/v1/keepers/asks`,
 *   `/api/v1/dashboard/board`
 *
 * The operator accounts (`/api/v1/runtime/accounts`) and their usage history
 * are Admin reads (`../runtime/operator-accounts-read.ts`): another session
 * sends neither request and reads them as absent.
 */

import { graphql, readInlineData } from 'relay-runtime'
import { batch } from '@preact/signals-react'
import { err, ok, type Result } from '../../lib/result'
import { authSession, canAccessAdmin, canAccessMemberWorkspace } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { apiGet, apiGetV2, type ApiError } from '../../core/transport'
import { decodeKeeperAsksWire, decodeToolApprovalsWire } from '../../api/hitl-decoders'
import { GoalSourceUnavailableError, GoalStoreEnvelopeError } from '../../api/dashboard-goals'
import { mapRelayPhaseKind, relayGoalStoreUnavailableError } from '../work/planning-relay'
import type { PulseGoalRow_goal$key } from '../../__generated__/PulseGoalRow_goal.graphql'
import type { PulseGoalsQuery } from '../../__generated__/PulseGoalsQuery.graphql'
import { decodeKeeperLaneFailures, decodeKeeperPathRest } from '../../api/keeper-diagnostics'
import { decodeValidatedTurnSlots } from '../keepers/turn-context'
import { decodeRuntimeMetrics24h, type RuntimeMetrics24hSnapshot } from '../runtime/quota-scope-view'
import { loadRuntimeResolved, type RuntimeAccountsPayload, type RuntimeResolvedPayload } from '../runtime/types'
import {
  canReadOperatorAccounts,
  loadRuntimeAccounts,
  readRuntimeAccounts,
  RUNTIME_ACCOUNTS_TOPICS,
} from '../runtime/operator-accounts-read'
import { observedAbsent, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { timeWindowProviderDays, type TimeWindow } from '../../core/time-window'
import { fetchPulseTaskLoop, type TaskLoopReading } from './pulse-task-loop'
import type {
  PulseApprovalItem,
  PulseAskItem,
  PulseBoardPost,
  PulseCandleDigest,
  PulseGoalSummary,
  PulseGoalsSnapshot,
  PulseKeeperCostRow,
  PulseKeeperRow,
  PulseProviderUsagePoint,
  PulseProviderUsageSnapshot,
  PulseReportedNoWindows,
  PulseShellSnapshot,
  PulseTurnFailureStreak,
  PulseTurnSlot,
  PulseUsageUtilization,
  PulseWorldMemoryDigest,
} from './types'

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function asStr(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

function asNum(v: unknown): number | null {
  return typeof v === 'number' && Number.isFinite(v) ? v : null
}

/** The run of failed turns: a whole count above zero, and its start: a
 *  number, or null when the server does not know it. Any other shape is no
 *  streak: not a streak of zero, and not a streak whose start is not known. */
function decodeTurnFailureStreak(raw: unknown): PulseTurnFailureStreak | null {
  if (!isRecord(raw)) return null
  const count = raw.count
  if (typeof count !== 'number' || !Number.isInteger(count) || count <= 0) return null
  const rawSince = raw.since ?? null
  if (rawSince === null) return { count, since: null }
  const since = asNum(rawSince)
  return since === null ? null : { count, since }
}

export function decodeShell(raw: unknown): PulseShellSnapshot {
  const rec = isRecord(raw) ? raw : {}
  const counts = isRecord(rec.counts) ? rec.counts : {}
  const scorecard = isRecord(rec.scorecard_24h) ? rec.scorecard_24h : {}
  const status = isRecord(rec.status) ? rec.status : {}
  const groups = rec.groups === undefined ? [] : decodeDashboardShellGroups(rec.groups)

  return {
    generated_at: asStr(rec.generated_at),
    project: asStr(status.project) ?? asStr(rec.project),
    version: asStr(status.version) ?? asStr(rec.version),
    counts: {
      agents: asNum(counts.agents),
      tasks: asNum(counts.tasks),
      tasks_done_24h: asNum(counts.tasks_done_24h),
      keepers: asNum(counts.keepers),
      configured_keepers: asNum(rec.configured_keepers) ?? asNum(counts.configured_keepers),
      total_runtimes: asNum(counts.total_runtimes),
    },
    scorecard: {
      tasks_done_24h: asNum(scorecard.tasks_done_24h),
      tasks_awaiting_verification: asNum(scorecard.tasks_awaiting_verification),
      tasks_in_progress: asNum(scorecard.tasks_in_progress),
      unanswered_rejections: asNum(scorecard.unanswered_rejections),
      oldest_unanswered_rejection_at: asStr(scorecard.oldest_unanswered_rejection_at),
      turns_24h: asNum(scorecard.turns_24h),
      cost_24h_usd: asNum(scorecard.cost_24h_usd),
      verifications_passed_24h: asNum(scorecard.verifications_passed_24h),
      verifications_rejected_24h: asNum(scorecard.verifications_rejected_24h),
      goals_completed_24h: asNum(scorecard.goals_completed_24h),
    },
    groups,
  }
}

function decodeTurnSlots(raw: unknown): { known_since: number; slots: PulseTurnSlot[] } | null {
  return decodeValidatedTurnSlots(raw, { requireStartsAt: true })
}

export function decodePulseKeepers(raw: unknown): PulseKeeperRow[] {
  const rec = isRecord(raw) ? raw : {}
  const list = Array.isArray(rec.keepers) ? rec.keepers : []
  const rows: PulseKeeperRow[] = []

  for (const item of list) {
    if (!isRecord(item)) continue
    const name = asStr(item.name)
    if (!name) continue
    const meta = isRecord(item.meta) ? item.meta : null
    const issue = isRecord(item.effective_meta_error) ? asStr(item.effective_meta_error.message) : null
    const lastFailureRaw = isRecord(item.last_failure) ? item.last_failure : null
    const lastFailure = lastFailureRaw && asStr(lastFailureRaw.cause)
      ? { cause: asStr(lastFailureRaw.cause)!, at_unix: asNum(lastFailureRaw.at_unix) }
      : null
    const candleVal = typeof item.candle_balance_milli === 'string' || typeof item.candle_balance_milli === 'number'
      ? item.candle_balance_milli
      : null
    const ctxProvRaw = asStr(item.context_provenance)
    const contextProvenance = ctxProvRaw === 'measured' || ctxProvRaw === 'estimated' || ctxProvRaw === 'unavailable'
      ? ctxProvRaw
      : null

    rows.push({
      name,
      status: asStr(item.status) ?? 'unknown',
      phase: asStr(item.phase) ?? (issue ? 'error' : 'idle'),
      health: asStr(item.health) ?? (issue ? 'failing' : 'unknown'),
      paused: item.paused === true,
      keepalive_running: item.keepalive_running === true,
      runtime_id: asStr(item.runtime_id) ?? 'unassigned',
      sandbox_profile: meta ? asStr(meta.sandbox_profile) : null,
      context_ratio: asNum(item.context_ratio),
      context_tokens: asNum(item.context_tokens),
      context_max: asNum(item.context_max),
      context_provenance: contextProvenance,
      estimated_context_ratio: asNum(item.estimated_context_ratio),
      context_unavailable_reason: asStr(item.context_metrics_unavailable_reason),
      next_action: asStr(item.next_action),
      runtime_blocker_summary: asStr(item.runtime_blocker_summary),
      runtime_blocker_signature: asStr(item.runtime_blocker_signature),
      runtime_blocker_class: asStr(item.runtime_blocker_class),
      runtime_path_rest: decodeKeeperPathRest(item.runtime_path_rest),
      operator_disposition: asStr(item.operator_disposition),
      operator_disposition_reason: asStr(item.operator_disposition_reason),
      failing_since: asNum(item.failing_since),
      turn_failure_streak: decodeTurnFailureStreak(item.turn_failure_streak),
      runtime_lane_failures: decodeKeeperLaneFailures(item.runtime_lane_observation),
      last_failure: lastFailure,
      recent_turns: decodeTurnSlots(item.recent_turns),
      candle_balance_milli: candleVal,
      directory_issue: issue,
    })
  }
  return rows
}

function decodeCosts(raw: unknown): PulseKeeperCostRow[] {
  const rec = isRecord(raw) ? raw : {}
  const list = Array.isArray(rec.keepers) ? rec.keepers : []
  const out: PulseKeeperCostRow[] = []
  for (const item of list) {
    if (!isRecord(item)) continue
    const name = asStr(item.keeper_name)
    if (!name) continue
    out.push({
      keeper_name: name,
      total_cost_usd: asNum(item.total_cost_usd),
      cost_reported_samples: asNum(item.cost_reported_samples) ?? 0,
      cost_unreported_samples: asNum(item.cost_unreported_samples) ?? 0,
      total_tokens: asNum(item.total_tokens),
      sample_count: asNum(item.sample_count) ?? 0,
    })
  }
  return out
}

function decodeUsageUtilization(pt: Record<string, unknown>): PulseUsageUtilization | null {
  switch (pt.unit) {
    case 'fraction': {
      const value = asNum(pt.value)
      return value === null ? null : { unit: 'fraction', value }
    }
    case 'percent': {
      const value = asNum(pt.value)
      return value === null ? null : { unit: 'percent', value }
    }
    case 'usd': {
      const value = asNum(pt.value)
      if (value === null) return null
      if (pt.limit !== null && pt.limit !== undefined && asNum(pt.limit) === null) return null
      return { unit: 'usd', value, limit: asNum(pt.limit) }
    }
    case 'credit_balance': {
      const remaining = asNum(pt.remaining)
      return remaining === null ? null : { unit: 'credit_balance', remaining }
    }
    case 'credit_unlimited':
      return { unit: 'credit_unlimited' }
    case 'credit_overage':
      return typeof pt.in_use === 'boolean' ? { unit: 'credit_overage', in_use: pt.in_use } : null
    default:
      return null
  }
}

function decodeProviderUsagePoint(pt: unknown): PulseProviderUsagePoint | null {
  if (!isRecord(pt)) return null
  const scopeId = asStr(pt.scope_id)
  const source = asStr(pt.source)
  const kind = asStr(pt.kind)
  const observedAt = asNum(pt.observed_at)
  const utilization = decodeUsageUtilization(pt)
  if (!scopeId || !source || !kind || observedAt === null || !utilization) return null
  // `resets_at` is optional on the wire; a present non-number is a broken row,
  // not an unknown reset.
  if (pt.resets_at !== null && pt.resets_at !== undefined && asNum(pt.resets_at) === null) return null
  return {
    scope_id: scopeId,
    source,
    kind,
    limit_id: asStr(pt.limit_id),
    observed_at: observedAt,
    resets_at: asNum(pt.resets_at),
    utilization,
  }
}

export function decodeProviderUsage(raw: unknown): PulseProviderUsageSnapshot {
  if (!isRecord(raw)) return { state: 'unavailable', reason: 'invalid_provider_usage' }
  if (raw.state === 'unavailable') {
    return { state: 'unavailable', reason: asStr(raw.reason) ?? 'provider usage unavailable' }
  }
  if (!Array.isArray(raw.points)) return { state: 'unavailable', reason: 'provider usage response has no points' }
  const points: PulseProviderUsagePoint[] = []
  let undecodable = 0
  for (const pt of raw.points) {
    const point = decodeProviderUsagePoint(pt)
    if (point) points.push(point)
    else undecodable += 1
  }
  const reportedNoWindows: PulseReportedNoWindows[] = []
  if (Array.isArray(raw.reported_no_windows)) {
    for (const row of raw.reported_no_windows) {
      if (!isRecord(row)) continue
      const scopeId = asStr(row.scope_id)
      const observedAt = asNum(row.observed_at)
      if (scopeId && observedAt !== null) reportedNoWindows.push({ scope_id: scopeId, observed_at: observedAt })
    }
  }
  return {
    state: 'available',
    days: asNum(raw.days) ?? 1,
    points,
    reported_no_windows: reportedNoWindows,
    undecodable_points: undecodable,
  }
}

export function decodeApprovals(raw: unknown): PulseApprovalItem[] {
  const out: PulseApprovalItem[] = []
  for (const item of decodeToolApprovalsWire(raw)) {
    if (!item.hasExplicitApprovalId) continue
    out.push({
      approval_id: item.approvalId,
      keeper: item.keeper,
      tool_call_id: item.toolCallId,
      tool: item.tool,
      question: item.question,
      because: item.because === '' ? null : item.because,
      asked_at: item.askedAt,
      timeout_sec: item.timeoutSec,
    })
  }
  return out
}

function decodeAsks(raw: unknown): PulseAskItem[] {
  const decoded = decodeKeeperAsksWire(raw)
  if (!decoded.ok) throw new Error(decoded.error)
  return decoded.asks.map((ask) => ({
    ask_id: ask.askId,
    keeper: ask.keeper,
    summary: ask.promptSummary ?? 'Keeper 응답 대기',
    created_at: ask.askedAt,
    question_count: ask.questionCount,
  }))
}

const pulseGoalRowFragment = graphql`
  fragment PulseGoalRow_goal on Goal @inline {
    goalId
    title
    phase {
      kind
    }
    updatedAt
    linkedTaskSummary {
      total
      done
      awaitingVerification
    }
    pendingApprovalCount
    linkedKeeperNames
  }
`

const pulseGoalsQuery = graphql`
  query PulseGoalsQuery {
    goals {
      __typename
      ... on GoalsSnapshot {
        pendingApprovalsTotal
        goals {
          ...PulseGoalRow_goal
        }
      }
      ... on ApprovalQueueUnavailable {
        title
        operatorDetail
      }
      ... on GoalStoreUnavailable {
        reason
        field
        file
        mirror {
          status
          goalCount
        }
        resetStep
      }
      ... on GoalTaskLinksUnavailable {
        detail
      }
    }
  }
`

export type RelayPulseGoalsUnion =
  | {
      readonly __typename: 'GoalsSnapshot'
      readonly pendingApprovalsTotal: number
      readonly goals: readonly {
        readonly goalId: string
        readonly title: string
        readonly phase: { readonly kind: string }
        readonly updatedAt: string
        readonly linkedTaskSummary: {
          readonly total: number
          readonly done: number
          readonly awaitingVerification: number
        }
        readonly pendingApprovalCount: number
        readonly linkedKeeperNames: readonly string[]
      }[]
    }
  | {
      readonly __typename: 'ApprovalQueueUnavailable'
      readonly title: string
      readonly operatorDetail: string
    }
  | {
      readonly __typename: 'GoalStoreUnavailable'
      readonly reason: string
      readonly field: string | null | undefined
      readonly file: string
      readonly mirror: {
        readonly status: string
        readonly goalCount: number | null | undefined
      }
      readonly resetStep: string
    }
  | {
      readonly __typename: 'GoalTaskLinksUnavailable'
      readonly detail: string
    }
  | { readonly __typename: string }

function requireNonNegInt(value: number, label: string): number {
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new Error(`${label} 는 0 이상의 정수여야 합니다: ${value}`)
  }
  return value
}

export function mapRelayPulseGoals(raw: RelayPulseGoalsUnion): PulseGoalsSnapshot {
  if (raw.__typename === 'ApprovalQueueUnavailable') {
    const u = raw as { readonly title: string; readonly operatorDetail: string }
    return { state: 'approval_queue_unavailable', title: u.title, detail: u.operatorDetail }
  }
  if (raw.__typename === 'GoalStoreUnavailable') {
    throw relayGoalStoreUnavailableError(
      raw as {
        readonly reason: string
        readonly field: string | null | undefined
        readonly file: string
        readonly mirror: { readonly status: string; readonly goalCount: number | null | undefined }
        readonly resetStep: string
      },
    )
  }
  if (raw.__typename === 'GoalTaskLinksUnavailable') {
    const u = raw as { readonly detail: string }
    if (u.detail.trim().length === 0) {
      throw new GoalStoreEnvelopeError('goal_task_links_unavailable carries no error line')
    }
    throw new GoalSourceUnavailableError({ kind: 'links_unavailable', detail: u.detail })
  }
  if (raw.__typename !== 'GoalsSnapshot') {
    throw new Error(`알 수 없는 GoalsResult 분기: ${raw.__typename}`)
  }
  const snap = raw as Extract<RelayPulseGoalsUnion, { readonly __typename: 'GoalsSnapshot' }>
  const pendingApprovalTotal = requireNonNegInt(snap.pendingApprovalsTotal, 'pendingApprovalsTotal')
  const goals: PulseGoalSummary[] = snap.goals.map((g) => {
    let phase: string | null
    try {
      phase = mapRelayPhaseKind(g.phase.kind)
    } catch {
      phase = null
    }
    return {
      id: g.goalId,
      title: g.title,
      phase,
      task_count: requireNonNegInt(g.linkedTaskSummary.total, 'linkedTaskSummary.total'),
      task_done_count: requireNonNegInt(g.linkedTaskSummary.done, 'linkedTaskSummary.done'),
      awaiting_verification_count: requireNonNegInt(
        g.linkedTaskSummary.awaitingVerification,
        'linkedTaskSummary.awaitingVerification',
      ),
      pending_approval_count: requireNonNegInt(g.pendingApprovalCount, 'pendingApprovalCount'),
      sub_goal_count: 0,
      verification_status: null,
      linked_keeper_names: g.linkedKeeperNames.filter((name) => name.trim().length > 0),
      updated_at: g.updatedAt.trim().length > 0 ? g.updatedAt : null,
    }
  })
  return {
    state: 'ready',
    goals,
    pending_approval_total: pendingApprovalTotal,
  }
}

async function fetchPulseGoals(signal: AbortSignal): Promise<Result<PulseGoalsSnapshot, ApiError>> {
  const res = await fetchRelayQuery<PulseGoalsQuery>(pulseGoalsQuery, {}, { signal })
  if (!res.ok) return res
  const payload = res.value.goals
  try {
    if (payload.__typename === 'GoalsSnapshot') {
      const goals = payload.goals.map((ref) =>
        readInlineData<PulseGoalRow_goal$key>(pulseGoalRowFragment, ref),
      )
      return ok(
        mapRelayPulseGoals({
          __typename: 'GoalsSnapshot',
          pendingApprovalsTotal: payload.pendingApprovalsTotal,
          goals,
        }),
      )
    }
    return ok(mapRelayPulseGoals(payload))
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : 'Goal 응답 형식이 잘못되었습니다.'
    return err({
      kind: 'decode',
      status: 200,
      code: cause instanceof GoalSourceUnavailableError
        ? (cause.unavailable.kind === 'unavailable' ? 'goal_store_unavailable' : 'goal_task_links_unavailable')
        : 'decode_failed',
      message,
      retryable: false,
      cause,
    })
  }
}

function decodeBoardPosts(raw: unknown): PulseBoardPost[] {
  const rec = isRecord(raw) ? raw : {}
  const list = Array.isArray(rec.posts) ? rec.posts : []
  const out: PulseBoardPost[] = []
  for (const p of list) {
    if (!isRecord(p)) continue
    const id = asStr(p.id)
    const author = asStr(p.author)
    if (!id || !author) continue
    const mentions = Array.isArray(p.mentions)
      ? p.mentions.filter((x): x is string => typeof x === 'string')
      : []
    const meta = isRecord(p.meta) ? p.meta : null
    const successionParent = asStr(p.succession_parent_id)
      ?? (meta ? asStr(meta.succession_parent_id) : null)
    out.push({
      id,
      title: asStr(p.title) ?? '',
      body: asStr(p.body) ?? '',
      author,
      hearth: asStr(p.hearth),
      created_at: asStr(p.created_at),
      reply_count: asNum(p.comment_count) ?? asNum(p.reply_count) ?? 0,
      mentions,
      succession_parent_id: successionParent,
    })
  }
  return out
}

function decodeWorldMemory(raw: unknown): PulseWorldMemoryDigest {
  if (!isRecord(raw)) {
    throw new Error('World Memory 응답 형식이 잘못되었습니다.')
  }
  if (raw.ledger_state !== 'available' && raw.ledger_state !== 'missing') {
    throw new Error('World Memory ledger_state 값을 확인할 수 없습니다.')
  }
  const inv = isRecord(raw.inventory) ? raw.inventory : {}
  const mvcc = isRecord(raw.world_mvcc) ? raw.world_mvcc : null
  const briefing = isRecord(raw.briefing) ? raw.briefing : {}
  return {
    source: asStr(raw.source),
    ledger_state: raw.ledger_state,
    claims_count: asNum(inv.claims_count) ?? 0,
    facts_count: asNum(inv.facts_count) ?? 0,
    conflicts_count: asNum(inv.conflicts_count) ?? 0,
    briefing_status: asStr(briefing.status) ?? 'absent',
    briefing_text: asStr(briefing.text),
    wiki_count: mvcc ? asNum(mvcc.wiki_count) : null,
    artifact_count: mvcc ? asNum(mvcc.artifact_count) : null,
  }
}

function decodeCandleDigest(raw: unknown): PulseCandleDigest {
  if (!isRecord(raw)) {
    throw new Error('Candle 원장 응답 형식이 잘못되었습니다.')
  }
  if (raw.ledger_state !== 'present' && raw.ledger_state !== 'missing') {
    throw new Error('Candle 원장 ledger_state 값을 확인할 수 없습니다.')
  }
  const policy = isRecord(raw.policy) ? raw.policy : {}
  const halfLife = isRecord(policy.half_life) ? policy.half_life : {}
  const supply = isRecord(raw.supply) ? raw.supply : {}
  const cfg = policy.configuration
  const policyConfig: PulseCandleDigest['policy_configuration'] =
    cfg === 'enabled' ? 'enabled' : cfg === 'disabled' ? 'disabled' : 'off'
  const readMilliStr = (v: unknown): string => {
    if (typeof v === 'string' && v.trim().length > 0) return v.trim()
    if (typeof v === 'number' && Number.isFinite(v)) return String(Math.trunc(v))
    return '0'
  }
  return {
    ledger_state: raw.ledger_state,
    total_events: asNum(raw.total_events) ?? 0,
    policy_configuration: policyConfig,
    disabled_reason: asStr(policy.disabled_reason),
    pricing_mode: asStr(policy.pricing_mode) ?? 'off',
    half_life_hours: asNum(halfLife.half_life_hours),
    issued_milli: readMilliStr(supply.issued_milli),
    burned_milli: readMilliStr(supply.burned_milli),
    circulating_milli: readMilliStr(supply.circulating_milli),
    active_keepers: asNum(supply.active_keepers) ?? 0,
  }
}

// Authoritative server bound: lib/dashboard/dashboard_http_keeper_feeds.ml:91
// enforces `keeper_costs_max_window_minutes = 1440` (>1440 returns HTTP 400).
export const KEEPER_COSTS_MAX_WINDOW_MINUTES = 1440

export const PULSE_CACHE_KEYS = {
  shell: 'pulse:shell',
  keepers: 'pulse:keepers',
  costs: 'pulse:costs:24h',
  usage: (win: TimeWindow) => `pulse:usage:${win}`,
  taskLoop: (win: TimeWindow) => `pulse:task-loop:${win}`,
  runtimeResolved: 'runtime:resolved',
  runtimeMetrics24h: 'runtime:metrics:24h',
  approvals: 'pulse:approvals',
  asks: 'pulse:asks',
  goals: 'pulse:goals',
  board: 'pulse:board',
  worldMemory: 'pulse:world-memory',
  candle: 'pulse:candle',
} as const

function wrapResult<T>(p: Promise<Result<T, ApiError>>): Promise<Result<T | null, ApiError>> {
  return p.then(r => (r.ok ? ok<T | null>(r.value) : r))
}

export interface PulseLoadBundle {
  readonly shell: Observed<PulseShellSnapshot>
  readonly keepers: Observed<readonly PulseKeeperRow[]>
  readonly costs: Observed<readonly PulseKeeperCostRow[]>
  readonly usage: Observed<PulseProviderUsageSnapshot>
  readonly runtimeResolved: Observed<RuntimeResolvedPayload>
  readonly runtimeAccounts: Observed<RuntimeAccountsPayload>
  readonly runtimeMetrics24h: Observed<RuntimeMetrics24hSnapshot>
  readonly approvals: Observed<readonly PulseApprovalItem[]>
  readonly asks: Observed<readonly PulseAskItem[]>
  readonly goals: Observed<PulseGoalsSnapshot>
  readonly board: Observed<readonly PulseBoardPost[]>
  readonly worldMemory: Observed<PulseWorldMemoryDigest>
  readonly candle: Observed<PulseCandleDigest>
  readonly taskLoop: Observed<TaskLoopReading>
}

export function readPulseBundle(win: TimeWindow): PulseLoadBundle {
  const canReadRuntimeMetrics = canAccessAdmin(authSession.value)
  const canReadAccounts = canReadOperatorAccounts(authSession.value)
  return {
    shell: resourceCache.observe<PulseShellSnapshot>(PULSE_CACHE_KEYS.shell).value,
    keepers: resourceCache.observe<readonly PulseKeeperRow[]>(PULSE_CACHE_KEYS.keepers).value,
    costs: resourceCache.observe<readonly PulseKeeperCostRow[]>(PULSE_CACHE_KEYS.costs).value,
    usage: canReadAccounts
      ? resourceCache.observe<PulseProviderUsageSnapshot>(PULSE_CACHE_KEYS.usage(win)).value
      : observedAbsent<PulseProviderUsageSnapshot>('admin_locked'),
    runtimeResolved: resourceCache.observe<RuntimeResolvedPayload>(PULSE_CACHE_KEYS.runtimeResolved).value,
    runtimeAccounts: readRuntimeAccounts(),
    runtimeMetrics24h: canReadRuntimeMetrics
      ? resourceCache.observe<RuntimeMetrics24hSnapshot>(PULSE_CACHE_KEYS.runtimeMetrics24h).value
      : observedAbsent<RuntimeMetrics24hSnapshot>('admin_locked'),
    approvals: resourceCache.observe<readonly PulseApprovalItem[]>(PULSE_CACHE_KEYS.approvals).value,
    asks: resourceCache.observe<readonly PulseAskItem[]>(PULSE_CACHE_KEYS.asks).value,
    goals: resourceCache.observe<PulseGoalsSnapshot>(PULSE_CACHE_KEYS.goals).value,
    board: resourceCache.observe<readonly PulseBoardPost[]>(PULSE_CACHE_KEYS.board).value,
    worldMemory: resourceCache.observe<PulseWorldMemoryDigest>(PULSE_CACHE_KEYS.worldMemory).value,
    candle: resourceCache.observe<PulseCandleDigest>(PULSE_CACHE_KEYS.candle).value,
    taskLoop: resourceCache.observe<TaskLoopReading>(PULSE_CACHE_KEYS.taskLoop(win)).value,
  }
}

const PULSE_RESOURCE_TOPICS = {
  shell: ['keeper', 'keeper_row_changed', 'keeper_roster_changed', 'task', 'goal', 'goal_projection_changed', 'shell', 'runtime_resolved'],
  keepers: ['keeper', 'keeper_row_changed', 'keeper_roster_changed', 'keeper_turn_complete', 'provider_standing', 'keeper_turn', 'keeper_lifecycle'],
  costs: ['keeper_turn', 'keeper_turn_complete', 'cost'],
  // The usage history moves only with a usage report; a standing change
  // moves the runtime document.
  usage: ['provider_usage'],
  runtimeResolved: ['runtime', 'runtime_resolved', 'provider_standing', 'quota', 'config'],
  runtimeAccounts: RUNTIME_ACCOUNTS_TOPICS,
  runtimeMetrics24h: ['runtime_metrics', 'model_metrics', 'telemetry'],
  approvals: ['tool_approval', 'keeper_tool_approval_waits_changed', 'keeper_turn'],
  asks: ['keeper_ask', 'keeper_asks_changed', 'ask'],
  goals: ['goal', 'goals', 'goal_projection_changed', 'verification_requests', 'task'],
  board: ['board', 'board_changed', 'board_post', 'board_comment'],
  worldMemory: ['memory', 'world_memory'],
  taskLoop: ['task'],
  candle: ['candle', 'goal'],
} as const

export const PULSE_OBSERVER_TOPICS: ReadonlySet<string> = new Set<string>([
  ...PULSE_RESOURCE_TOPICS.shell,
  ...PULSE_RESOURCE_TOPICS.keepers,
  ...PULSE_RESOURCE_TOPICS.costs,
  ...PULSE_RESOURCE_TOPICS.usage,
  ...PULSE_RESOURCE_TOPICS.runtimeResolved,
  ...PULSE_RESOURCE_TOPICS.runtimeAccounts,
  ...PULSE_RESOURCE_TOPICS.runtimeMetrics24h,
  ...PULSE_RESOURCE_TOPICS.approvals,
  ...PULSE_RESOURCE_TOPICS.asks,
  ...PULSE_RESOURCE_TOPICS.goals,
  ...PULSE_RESOURCE_TOPICS.board,
  ...PULSE_RESOURCE_TOPICS.worldMemory,
  ...PULSE_RESOURCE_TOPICS.taskLoop,
  ...PULSE_RESOURCE_TOPICS.candle,
])

export async function loadPulseBundle(
  win: TimeWindow,
  reason: FetchReason = 'mount',
): Promise<void> {
  const cur = authSession.peek()
  if (!canAccessMemberWorkspace(cur)) return
  const usageDays = timeWindowProviderDays(win)
  const canReadRuntimeMetrics = canAccessAdmin(cur)
  const canReadAccounts = canReadOperatorAccounts(cur)

  const tasks = batch(() => [
    resourceCache.fetch<PulseShellSnapshot>(
      PULSE_CACHE_KEYS.shell,
      (signal) => wrapResult(apiGet('/api/v1/dashboard/shell', { signal, decode: decodeShell })),
      { ttlMs: 15_000, topics: PULSE_RESOURCE_TOPICS.shell, reason },
    ),
    resourceCache.fetch<readonly PulseKeeperRow[]>(
      PULSE_CACHE_KEYS.keepers,
      (signal) => wrapResult(apiGet('/api/v1/gate/keepers?detailed=true', { signal, decode: decodePulseKeepers })),
      { ttlMs: 12_000, topics: PULSE_RESOURCE_TOPICS.keepers, reason, retainOnRetryableError: true },
    ),
    resourceCache.fetch<readonly PulseKeeperCostRow[]>(
      PULSE_CACHE_KEYS.costs,
      (signal) => wrapResult(apiGet(`/api/v1/dashboard/keeper-costs?window=${KEEPER_COSTS_MAX_WINDOW_MINUTES}`, { signal, decode: decodeCosts })),
      { ttlMs: 30_000, topics: PULSE_RESOURCE_TOPICS.costs, reason, retainOnRetryableError: true },
    ),
    canReadAccounts
      ? resourceCache.fetch<PulseProviderUsageSnapshot>(
          PULSE_CACHE_KEYS.usage(win),
          (signal) => wrapResult(apiGet(`/api/v1/dashboard/provider-usage-history?days=${usageDays}`, { signal, decode: decodeProviderUsage })),
          { ttlMs: 60_000, topics: PULSE_RESOURCE_TOPICS.usage, reason },
        )
      : Promise.resolve(observedAbsent<PulseProviderUsageSnapshot>('admin_locked')),
    resourceCache.fetch<RuntimeResolvedPayload>(
      PULSE_CACHE_KEYS.runtimeResolved,
      (signal) => wrapResult(loadRuntimeResolved(signal)),
      { ttlMs: 15_000, topics: PULSE_RESOURCE_TOPICS.runtimeResolved, reason, retainOnRetryableError: true },
    ),
    loadRuntimeAccounts(reason),
    canReadRuntimeMetrics
      ? resourceCache.fetch<RuntimeMetrics24hSnapshot>(
          PULSE_CACHE_KEYS.runtimeMetrics24h,
          (signal) => wrapResult(apiGet('/api/v1/runtime/metrics', { signal, decode: decodeRuntimeMetrics24h })),
          { ttlMs: 30_000, topics: PULSE_RESOURCE_TOPICS.runtimeMetrics24h, reason },
        )
      : Promise.resolve(observedAbsent<RuntimeMetrics24hSnapshot>('admin_locked')),
    resourceCache.fetch<readonly PulseApprovalItem[]>(
      PULSE_CACHE_KEYS.approvals,
      (signal) => wrapResult(apiGet('/api/v1/keepers/tool-approvals', { signal, decode: decodeApprovals })),
      { ttlMs: 10_000, topics: PULSE_RESOURCE_TOPICS.approvals, reason },
    ),
    resourceCache.fetch<readonly PulseAskItem[]>(
      PULSE_CACHE_KEYS.asks,
      (signal) => wrapResult(apiGet('/api/v1/keepers/asks?include_resolved=false', { signal, decode: decodeAsks })),
      { ttlMs: 10_000, topics: PULSE_RESOURCE_TOPICS.asks, reason },
    ),
    resourceCache.fetch<PulseGoalsSnapshot>(
      PULSE_CACHE_KEYS.goals,
      (signal) => wrapResult(fetchPulseGoals(signal)),
      { ttlMs: 20_000, topics: PULSE_RESOURCE_TOPICS.goals, reason, retainOnRetryableError: true },
    ),
    resourceCache.fetch<readonly PulseBoardPost[]>(
      PULSE_CACHE_KEYS.board,
      (signal) => wrapResult(apiGet('/api/v1/dashboard/board?sort_by=recent&limit=24&exclude_system=true', { signal, decode: decodeBoardPosts })),
      { ttlMs: 20_000, topics: PULSE_RESOURCE_TOPICS.board, reason, retainOnRetryableError: true },
    ),
    resourceCache.fetch<TaskLoopReading>(
      PULSE_CACHE_KEYS.taskLoop(win),
      (signal) => wrapResult(fetchPulseTaskLoop(win, signal)),
      { ttlMs: 60_000, topics: PULSE_RESOURCE_TOPICS.taskLoop, reason, retainOnRetryableError: true },
    ),
    resourceCache.fetch<PulseWorldMemoryDigest>(
      PULSE_CACHE_KEYS.worldMemory,
      (signal) => wrapResult(apiGetV2('/api/v1/memory/world', { signal, decode: decodeWorldMemory })),
      { ttlMs: 30_000, topics: PULSE_RESOURCE_TOPICS.worldMemory, reason },
    ),
    resourceCache.fetch<PulseCandleDigest>(
      PULSE_CACHE_KEYS.candle,
      (signal) => wrapResult(apiGetV2('/api/v1/candle/ledger?limit=20', { signal, decode: decodeCandleDigest })),
      { ttlMs: 30_000, topics: PULSE_RESOURCE_TOPICS.candle, reason },
    ),
  ])
  await Promise.all(tasks)
}
