import { decodeDashboardShellGroups } from '../../api/dashboard-shell-groups'
/**
 * Pulse Workspace — Epoch-fenced, ResourceCache-backed data loaders.
 *
 * Respects all 3 wire envelopes from #36:
 * - V2Envelope (`apiGetV2`): `/api/v1/candle/ledger`
 * - Relay GraphQL (`fetchRelayQuery`): `Query.goals` (`PulseGoalsQuery`),
 *   `Query.keeperToolApprovals` (`KeeperToolApprovalsQuery`),
 *   `Query.keeperCosts` (`PulseDataKeeperCostsQuery`),
 *   `Query.runtimeMetrics` (`PulseDataRuntimeMetricsQuery`),
 *   `Query.worldMemory` (`PulseDataWorldMemoryQuery`),
 *   `Query.dashboardShell` (`PulseDataShellQuery`),
 *   `Query.boardPosts` (`PulseDataBoardPostsQuery`),
 *   `Query.keeperAsks` (`PulseDataKeeperAsksQuery`),
 *   `Query.keepers` (`PulseDataKeepersQuery`)
 *
 * The operator accounts (`/api/v1/runtime/accounts`) are an Admin read
 * (`../runtime/operator-accounts-read.ts`): another session sends no request
 * and reads them as absent.
 */

import { graphql, readInlineData } from 'relay-runtime'
import { batch } from '@preact/signals-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { err, ok, type Result } from '../../lib/result'
import { authSession, canAccessAdmin, canAccessMemberWorkspace } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { apiGetV2, type ApiError } from '../../core/transport'
import { readKeeperToolApprovals, type KeeperToolApprovalRow } from '../../api/keeper-tool-approvals'
import { GoalSourceUnavailableError, GoalStoreEnvelopeError } from '../../api/dashboard-goals'
import { mapRelayPhaseKind, relayGoalStoreUnavailableError } from '../work/planning-relay'
import type { DashboardShellGroup } from '../../types/dashboard-execution'
import type { PulseGoalRow_goal$key } from '../../__generated__/PulseGoalRow_goal.graphql'
import type { PulseGoalsQuery } from '../../__generated__/PulseGoalsQuery.graphql'
import type { PulseDataKeeperCostsQuery } from '../../__generated__/PulseDataKeeperCostsQuery.graphql'
import type {
  PulseDataBoardPostsQuery,
  PulseDataBoardPostsQuery$data,
} from '../../__generated__/PulseDataBoardPostsQuery.graphql'
import type {
  PulseDataKeeperAsksQuery,
  PulseDataKeeperAsksQuery$data,
} from '../../__generated__/PulseDataKeeperAsksQuery.graphql'
import type {
  PulseDataKeepersQuery,
  PulseDataKeepersQuery$data,
} from '../../__generated__/PulseDataKeepersQuery.graphql'
import type {
  PulseDataRuntimeMetricsQuery,
  PulseDataRuntimeMetricsQuery$data,
} from '../../__generated__/PulseDataRuntimeMetricsQuery.graphql'
import type {
  PulseDataShellQuery,
  PulseDataShellQuery$data,
} from '../../__generated__/PulseDataShellQuery.graphql'
import type {
  PulseDataWorldMemoryQuery,
  PulseDataWorldMemoryQuery$data,
} from '../../__generated__/PulseDataWorldMemoryQuery.graphql'
import { decodeKeeperAttention, decodeKeeperLaneFailures, decodeKeeperPathRest } from '../../api/keeper-diagnostics'
import { decodeValidatedTurnSlots } from '../keepers/turn-context'
import type {
  PairedCacheInput,
  RuntimeCallMetricRow,
  RuntimeMetricBucket,
  RuntimeMetrics24hSnapshot,
} from '../runtime/quota-scope-view'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_TOPICS,
  type RuntimeAccountsPayload,
  type RuntimeResolvedPayload,
} from '../runtime/types'
import {
  loadRuntimeAccounts,
  readRuntimeAccounts,
  RUNTIME_ACCOUNTS_TOPICS,
} from '../runtime/operator-accounts-read'
import { observedAbsent, resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type {
  PulseApprovalItem,
  PulseAskItem,
  PulseBoardPost,
  PulseCandleDigest,
  PulseGoalSummary,
  PulseGoalsSnapshot,
  PulseKeeperCostRow,
  PulseKeeperRow,
  PulseShellSnapshot,
  PulseTurnFailureStreak,
  PulseTurnSlot,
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
      verifications_passed_24h: asNum(scorecard.verifications_passed_24h),
      verifications_rejected_24h: asNum(scorecard.verifications_rejected_24h),
      goals_completed_24h: asNum(scorecard.goals_completed_24h),
    },
    groups,
  }
}

const pulseDataShellQuery = graphql`
  query PulseDataShellQuery {
    dashboardShell {
      generatedAt
      status {
        project
        version
      }
      counts {
        agents
        tasks
        tasksDone24h
        keepers
        configuredKeepers
        totalRuntimes
      }
      scorecard24h {
        tasksDone24h
        tasksAwaitingVerification
        tasksInProgress
        unansweredRejections
        oldestUnansweredRejectionAt
        turns24h
        verificationsPassed24h
        verificationsRejected24h
        goalsCompleted24h
      }
      groups {
        group
        keeperCount
        keepers
      }
    }
  }
`

export function mapRelayPulseShell(
  shell: PulseDataShellQuery$data['dashboardShell'] | null | undefined,
): Result<PulseShellSnapshot, ApiError> {
  if (!shell || !isRecord(shell.status) || !isRecord(shell.counts) || !Array.isArray(shell.groups as unknown)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_dashboard_shell',
      message: 'Query.dashboardShell 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  const groups: DashboardShellGroup[] = []
  for (const row of shell.groups) {
    if (
      !isRecord(row)
      || !(row.group === null || (typeof row.group === 'string' && row.group.trim().length > 0))
      || typeof row.keeperCount !== 'number'
      || !Array.isArray(row.keepers as unknown)
      || row.keeperCount !== row.keepers.length
      || !row.keepers.every((keeper): keeper is string => typeof keeper === 'string' && keeper.trim().length > 0)
    ) {
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_dashboard_shell',
        message: 'Invalid Dashboard shell group',
        retryable: false,
      })
    }
    groups.push({
      group: row.group,
      keeper_count: row.keeperCount,
      keepers: row.keepers,
    })
  }
  const scorecard = isRecord(shell.scorecard24h) ? shell.scorecard24h : null
  return ok({
    generated_at: asStr(shell.generatedAt),
    project: asStr(shell.status.project),
    version: asStr(shell.status.version),
    counts: {
      agents: asNum(shell.counts.agents),
      tasks: asNum(shell.counts.tasks),
      tasks_done_24h: asNum(shell.counts.tasksDone24h),
      keepers: asNum(shell.counts.keepers),
      configured_keepers: asNum(shell.counts.configuredKeepers),
      total_runtimes: asNum(shell.counts.totalRuntimes),
    },
    scorecard: {
      tasks_done_24h: asNum(scorecard?.tasksDone24h),
      tasks_awaiting_verification: asNum(scorecard?.tasksAwaitingVerification),
      tasks_in_progress: asNum(scorecard?.tasksInProgress),
      unanswered_rejections: asNum(scorecard?.unansweredRejections),
      oldest_unanswered_rejection_at: asStr(scorecard?.oldestUnansweredRejectionAt),
      turns_24h: asNum(scorecard?.turns24h),
      verifications_passed_24h: asNum(scorecard?.verificationsPassed24h),
      verifications_rejected_24h: asNum(scorecard?.verificationsRejected24h),
      goals_completed_24h: asNum(scorecard?.goalsCompleted24h),
    },
    groups,
  })
}

async function fetchPulseShell(signal: AbortSignal): Promise<Result<PulseShellSnapshot, ApiError>> {
  const res = await fetchRelayQuery<PulseDataShellQuery>(pulseDataShellQuery, {}, { signal })
  if (!res.ok) return res
  return mapRelayPulseShell(res.value.dashboardShell)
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
      attention: issue !== null ? { state: 'blocked', summary: issue } : decodeKeeperAttention(item.attention),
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

const pulseDataKeepersQuery = graphql`
  query PulseDataKeepersQuery {
    keepers {
      keepers {
        __typename
        ... on KeeperRosterReady {
          name
          status
          phase
          health
          paused
          keepaliveRunning
          runtimeId
          meta {
            sandboxProfile
          }
          context {
            contextRatio
            contextTokens
            contextMax
            provenance
            estimatedContextRatio
            metricsUnavailableReason
          }
          nextAction
          attention {
            state
            summary
          }
          runtimeBlockerSummary
          runtimeBlockerSignature
          runtimePathRest {
            status
            runtimeId
            releaseAt
            releaseBasis
          }
          operatorDisposition
          operatorDispositionReason
          failingSince
          turnFailureStreak {
            count
            since
          }
          runtimeLaneObservationJson
          lastFailure {
            cause
            atUnix
          }
          recentTurns {
            knownSince
            slots {
              startsAt
              ok
              rested
              failed
              scheduled
              reacted
              chat
              own
              unknown
            }
          }
          candleBalanceMilli
        }
        ... on KeeperRosterDeclared {
          name
          status
          phase
          keepaliveRunning
          attention {
            state
            summary
          }
          candleBalanceMilli
        }
        ... on KeeperRosterUnreadable {
          name
          keepaliveRunning
          effectiveMetaError {
            message
          }
          persistedMeta {
            sandboxProfile
          }
          candleBalanceMilli
        }
      }
    }
  }
`

function parseJsonStringOrNull(raw: string | null | undefined): unknown {
  if (typeof raw !== 'string' || raw.trim().length === 0) return null
  try {
    return JSON.parse(raw) as unknown
  } catch {
    return null
  }
}

function mapPulseContextProvenance(
  provenance: 'MEASURED' | 'ESTIMATED' | 'UNAVAILABLE' | '%future added value',
): Result<'measured' | 'estimated' | 'unavailable', ApiError> {
  switch (provenance) {
    case 'MEASURED':
      return ok('measured')
    case 'ESTIMATED':
      return ok('estimated')
    case 'UNAVAILABLE':
      return ok('unavailable')
    default: {
      const unknownProv: '%future added value' = provenance
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_roster',
        message: `Query.keepers: 알 수 없는 KeeperContextProvenance 값: ${String(unknownProv)}`,
        retryable: false,
      })
    }
  }
}

function mapPulseAttention(
  attention: { readonly state: 'CLEAR' | 'RETRYING' | 'BLOCKED' | '%future added value'; readonly summary: string | null | undefined },
): Result<PulseKeeperRow['attention'], ApiError> {
  switch (attention.state) {
    case 'CLEAR':
      return ok(decodeKeeperAttention({ state: 'clear', summary: attention.summary }))
    case 'RETRYING':
      return ok(decodeKeeperAttention({ state: 'retrying', summary: attention.summary }))
    case 'BLOCKED':
      return ok(decodeKeeperAttention({ state: 'blocked', summary: attention.summary }))
    default: {
      const unknownState: '%future added value' = attention.state
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_roster',
        message: `Query.keepers: 알 수 없는 KeeperAttentionState 값: ${String(unknownState)}`,
        retryable: false,
      })
    }
  }
}

function mapPulsePathRestStatus(
  status: 'SERVING' | 'RESTING' | '%future added value',
): Result<'serving' | 'resting', ApiError> {
  switch (status) {
    case 'SERVING':
      return ok('serving')
    case 'RESTING':
      return ok('resting')
    default: {
      const unknownStatus: '%future added value' = status
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_roster',
        message: `Query.keepers: 알 수 없는 KeeperPathRestStatus 값: ${String(unknownStatus)}`,
        retryable: false,
      })
    }
  }
}

export function mapRelayPulseKeepers(
  page: PulseDataKeepersQuery$data['keepers'] | null | undefined,
): Result<readonly PulseKeeperRow[], ApiError> {
  if (!page || !Array.isArray(page.keepers as unknown)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_roster',
      message: 'Query.keepers 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  const rows: PulseKeeperRow[] = []
  for (const item of page.keepers) {
    if (!isRecord(item)) {
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_roster',
        message: 'Query.keepers: Keeper 행 형식이 잘못되었습니다.',
        retryable: false,
      })
    }
    switch (item.__typename) {
      case 'KeeperRosterReady': {
        const name = asStr(item.name)
        if (!name) continue
        const provRes = mapPulseContextProvenance(item.context.provenance)
        if (!provRes.ok) return provRes
        const attRes = mapPulseAttention(item.attention)
        if (!attRes.ok) return attRes
        const restStatusRes = mapPulsePathRestStatus(item.runtimePathRest.status)
        if (!restStatusRes.ok) return restStatusRes
        const lastFailure = item.lastFailure && asStr(item.lastFailure.cause)
          ? { cause: asStr(item.lastFailure.cause)!, at_unix: asNum(item.lastFailure.atUnix) }
          : null
        const laneObs = parseJsonStringOrNull(item.runtimeLaneObservationJson)
        const recentTurns = item.recentTurns
          ? decodeTurnSlots({
              known_since: item.recentTurns.knownSince,
              slots: item.recentTurns.slots.map((slot) => ({
                starts_at: slot.startsAt,
                ok: slot.ok,
                rested: slot.rested,
                failed: slot.failed,
                scheduled: slot.scheduled,
                reacted: slot.reacted,
                chat: slot.chat,
                own: slot.own,
                unknown: slot.unknown,
              })),
            })
          : null
        rows.push({
          name,
          status: asStr(item.status) ?? 'unknown',
          phase: asStr(item.phase) ?? 'idle',
          health: asStr(item.health) ?? 'unknown',
          paused: item.paused === true,
          keepalive_running: item.keepaliveRunning === true,
          runtime_id: asStr(item.runtimeId) ?? 'unassigned',
          sandbox_profile: asStr(item.meta.sandboxProfile),
          context_ratio: asNum(item.context.contextRatio),
          context_tokens: asNum(item.context.contextTokens),
          context_max: asNum(item.context.contextMax),
          context_provenance: provRes.value,
          estimated_context_ratio: asNum(item.context.estimatedContextRatio),
          context_unavailable_reason: asStr(item.context.metricsUnavailableReason),
          next_action: asStr(item.nextAction),
          attention: attRes.value,
          runtime_blocker_summary: asStr(item.runtimeBlockerSummary),
          runtime_blocker_signature: asStr(item.runtimeBlockerSignature),
          runtime_blocker_class: null,
          runtime_path_rest: decodeKeeperPathRest({
            status: restStatusRes.value,
            runtime_id: item.runtimePathRest.runtimeId,
            release_at: item.runtimePathRest.releaseAt,
            release_basis: item.runtimePathRest.releaseBasis,
          }),
          operator_disposition: asStr(item.operatorDisposition),
          operator_disposition_reason: asStr(item.operatorDispositionReason),
          failing_since: asNum(item.failingSince),
          turn_failure_streak: item.turnFailureStreak
            ? decodeTurnFailureStreak({
                count: item.turnFailureStreak.count,
                since: item.turnFailureStreak.since,
              })
            : null,
          runtime_lane_failures: decodeKeeperLaneFailures(laneObs),
          last_failure: lastFailure,
          recent_turns: recentTurns,
          candle_balance_milli: item.candleBalanceMilli ?? null,
          directory_issue: null,
        })
        break
      }
      case 'KeeperRosterDeclared': {
        const name = asStr(item.name)
        if (!name) continue
        const attRes = mapPulseAttention(item.attention)
        if (!attRes.ok) return attRes
        rows.push({
          name,
          status: asStr(item.status) ?? 'unknown',
          phase: asStr(item.phase) ?? 'idle',
          health: 'unknown',
          paused: false,
          keepalive_running: item.keepaliveRunning === true,
          runtime_id: 'unassigned',
          sandbox_profile: null,
          context_ratio: null,
          context_tokens: null,
          context_max: null,
          context_provenance: null,
          estimated_context_ratio: null,
          context_unavailable_reason: null,
          next_action: null,
          attention: attRes.value,
          runtime_blocker_summary: null,
          runtime_blocker_signature: null,
          runtime_blocker_class: null,
          runtime_path_rest: null,
          operator_disposition: null,
          operator_disposition_reason: null,
          failing_since: null,
          turn_failure_streak: null,
          runtime_lane_failures: [],
          last_failure: null,
          recent_turns: null,
          candle_balance_milli: item.candleBalanceMilli ?? null,
          directory_issue: null,
        })
        break
      }
      case 'KeeperRosterUnreadable': {
        const name = asStr(item.name)
        if (!name) continue
        const issue = asStr(item.effectiveMetaError.message)
        rows.push({
          name,
          status: 'unknown',
          phase: issue ? 'error' : 'idle',
          health: issue ? 'failing' : 'unknown',
          paused: false,
          keepalive_running: item.keepaliveRunning === true,
          runtime_id: 'unassigned',
          sandbox_profile: item.persistedMeta ? asStr(item.persistedMeta.sandboxProfile) : null,
          context_ratio: null,
          context_tokens: null,
          context_max: null,
          context_provenance: null,
          estimated_context_ratio: null,
          context_unavailable_reason: null,
          next_action: null,
          attention: issue !== null ? { state: 'blocked', summary: issue } : { state: 'clear' },
          runtime_blocker_summary: null,
          runtime_blocker_signature: null,
          runtime_blocker_class: null,
          runtime_path_rest: null,
          operator_disposition: null,
          operator_disposition_reason: null,
          failing_since: null,
          turn_failure_streak: null,
          runtime_lane_failures: [],
          last_failure: null,
          recent_turns: null,
          candle_balance_milli: item.candleBalanceMilli ?? null,
          directory_issue: issue,
        })
        break
      }
      default: {
        const unknownRow: '%other' = item.__typename
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_keeper_roster',
          message: `Query.keepers: 알 수 없는 KeeperRosterRow 분기: ${String(unknownRow)}`,
          retryable: false,
        })
      }
    }
  }
  return ok(rows)
}

async function fetchPulseKeepers(
  signal: AbortSignal,
): Promise<Result<readonly PulseKeeperRow[], ApiError>> {
  const res = await fetchRelayQuery<PulseDataKeepersQuery>(
    pulseDataKeepersQuery,
    {},
    { signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
  )
  if (!res.ok) return res
  return mapRelayPulseKeepers(res.value.keepers)
}

const pulseDataKeeperCostsQuery = graphql`
  query PulseDataKeeperCostsQuery($windowMinutes: Int!) {
    keeperCosts(windowMinutes: $windowMinutes) {
      keepers {
        keeperName
        totalCostUsd
        totalTokens
        sampleCount
        costSamples {
          reported
          unreported
        }
      }
    }
  }
`

async function fetchPulseKeeperCosts(
  signal: AbortSignal,
): Promise<Result<readonly PulseKeeperCostRow[], ApiError>> {
  const res = await fetchRelayQuery<PulseDataKeeperCostsQuery>(
    pulseDataKeeperCostsQuery,
    { windowMinutes: KEEPER_COSTS_MAX_WINDOW_MINUTES },
    { signal },
  )
  if (!res.ok) return res
  const windowData = res.value.keeperCosts
  if (!isRecord(windowData) || !Array.isArray(windowData.keepers)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message: 'Keeper 비용 응답에서 keepers 목록을 확인할 수 없습니다.',
      retryable: false,
    })
  }
  const out: PulseKeeperCostRow[] = []
  for (const item of windowData.keepers) {
    if (!isRecord(item)) continue
    const name = asStr(item.keeperName)
    if (!name) continue
    const costSamples = isRecord(item.costSamples) ? item.costSamples : null
    out.push({
      keeper_name: name,
      total_cost_usd: asNum(item.totalCostUsd),
      cost_reported_samples: asNum(costSamples?.reported) ?? 0,
      cost_unreported_samples: asNum(costSamples?.unreported) ?? 0,
      total_tokens: asNum(item.totalTokens),
      sample_count: asNum(item.sampleCount) ?? 0,
    })
  }
  return ok(out)
}

export function pulseApprovalsOf(rows: readonly KeeperToolApprovalRow[]): PulseApprovalItem[] {
  return rows.map((row) => ({
    approval_id: row.approvalId,
    keeper: row.keeper,
    tool_call_id: row.toolCallId,
    tool: row.tool,
    question: row.question,
    because: row.because === '' ? null : row.because,
    asked_at: row.askedAt,
    timeout_sec: row.timeoutSec,
  }))
}

async function fetchPulseApprovals(signal: AbortSignal): Promise<Result<readonly PulseApprovalItem[], ApiError>> {
  const res = await readKeeperToolApprovals({ signal })
  return res.ok ? ok(pulseApprovalsOf(res.value)) : res
}

const pulseDataKeeperAsksQuery = graphql`
  query PulseDataKeeperAsksQuery {
    keeperAsks(includeResolved: false) {
      __typename
      ... on KeeperAsksList {
        asks {
          askId
          keeper
          askedAt
          questions {
            prompt
          }
          resolution {
            __typename
            ... on KeeperAskOpen {
              open
            }
            ... on KeeperAskAnswered {
              answeredAt
            }
            ... on KeeperAskWithdrawn {
              withdrawnAt
            }
          }
        }
      }
      ... on KeeperAsksNotFound {
        keeperName
        detail
      }
      ... on KeeperAsksUnavailable {
        detail
      }
    }
  }
`

export function mapRelayPulseKeeperAsks(
  result: PulseDataKeeperAsksQuery$data['keeperAsks'] | null | undefined,
): Result<readonly PulseAskItem[], ApiError> {
  if (!result) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_asks',
      message: 'Query.keeperAsks 응답이 비어 있습니다.',
      retryable: false,
    })
  }
  switch (result.__typename) {
    case 'KeeperAsksList': {
      if (!Array.isArray(result.asks as unknown)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_keeper_asks',
          message: 'Keeper 질문 응답에서 질문 목록을 확인할 수 없습니다.',
          retryable: false,
        })
      }
      const out: PulseAskItem[] = []
      for (const ask of result.asks) {
        if (!isRecord(ask) || !isRecord(ask.resolution)) {
          return err({
            kind: 'decode',
            status: 200,
            code: 'invalid_keeper_asks',
            message: 'Query.keeperAsks: 질문 행 형식이 잘못되었습니다.',
            retryable: false,
          })
        }
        switch (ask.resolution.__typename) {
          case 'KeeperAskOpen':
            break
          case 'KeeperAskAnswered':
          case 'KeeperAskWithdrawn':
            continue
          default: {
            const unknownResolution: '%other' = ask.resolution.__typename
            return err({
              kind: 'decode',
              status: 200,
              code: 'invalid_keeper_asks',
              message: `Query.keeperAsks: 알 수 없는 KeeperAskResolution 분기: ${String(unknownResolution)}`,
              retryable: false,
            })
          }
        }
        const askId = asStr(ask.askId)
        const keeper = asStr(ask.keeper)
        if (!askId || !keeper) continue
        const rawQuestions = Array.isArray(ask.questions as unknown) ? ask.questions : []
        let promptSummary: string | null = null
        for (const q of rawQuestions) {
          if (!isRecord(q)) continue
          const prompt = asStr(q.prompt)
          if (prompt) {
            promptSummary = prompt
            break
          }
        }
        out.push({
          ask_id: askId,
          keeper,
          summary: promptSummary ?? 'Keeper 응답 대기',
          created_at: asNum(ask.askedAt),
          question_count: Math.max(1, rawQuestions.length),
        })
      }
      return ok(out)
    }
    case 'KeeperAsksUnavailable':
      return err({
        kind: 'server',
        status: 503,
        code: 'keeper_asks_unavailable',
        message: asStr(result.detail) ?? 'Keeper 질문 저장소를 읽을 수 없습니다.',
        retryable: true,
      })
    case 'KeeperAsksNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'keeper_asks_not_found',
        message: asStr(result.detail) ?? 'Keeper 질문을 찾을 수 없습니다.',
        retryable: false,
      })
    default: {
      const unknownResult: '%other' = result.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_keeper_asks',
        message: `Query.keeperAsks: 알 수 없는 KeeperAsksResult 분기: ${String(unknownResult)}`,
        retryable: false,
      })
    }
  }
}

async function fetchPulseAsks(signal: AbortSignal): Promise<Result<readonly PulseAskItem[], ApiError>> {
  const res = await fetchRelayQuery<PulseDataKeeperAsksQuery>(pulseDataKeeperAsksQuery, {}, { signal })
  if (!res.ok) return res
  return mapRelayPulseKeeperAsks(res.value.keeperAsks)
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

const pulseDataBoardPostsQuery = graphql`
  query PulseDataBoardPostsQuery {
    boardPosts(sortBy: RECENT, limit: 24, excludeSystem: true) {
      posts {
        postId
        title
        body
        author
        hearth
        createdAtIso
        replyCount
        metaJson
      }
    }
  }
`

function parseBoardMetaSuccessionParent(metaJson: string | null | undefined): string | null {
  if (typeof metaJson !== 'string' || metaJson.trim().length === 0) return null
  try {
    const parsed: unknown = JSON.parse(metaJson)
    return isRecord(parsed) ? asStr(parsed.succession_parent_id) : null
  } catch {
    return null
  }
}

export function mapRelayPulseBoardPosts(
  page: PulseDataBoardPostsQuery$data['boardPosts'] | null | undefined,
): Result<readonly PulseBoardPost[], ApiError> {
  if (!page || !Array.isArray(page.posts as unknown)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_board_posts',
      message: 'Query.boardPosts 응답에서 posts 목록을 확인할 수 없습니다.',
      retryable: false,
    })
  }
  const out: PulseBoardPost[] = []
  for (const p of page.posts) {
    if (!isRecord(p)) continue
    const id = asStr(p.postId)
    const author = asStr(p.author)
    if (!id || !author) continue
    out.push({
      id,
      title: asStr(p.title) ?? '',
      body: asStr(p.body) ?? '',
      author,
      hearth: asStr(p.hearth),
      created_at: asStr(p.createdAtIso),
      reply_count: asNum(p.replyCount) ?? 0,
      mentions: [],
      succession_parent_id: parseBoardMetaSuccessionParent(p.metaJson),
    })
  }
  return ok(out)
}

async function fetchPulseBoardPosts(
  signal: AbortSignal,
): Promise<Result<readonly PulseBoardPost[], ApiError>> {
  const res = await fetchRelayQuery<PulseDataBoardPostsQuery>(pulseDataBoardPostsQuery, {}, { signal })
  if (!res.ok) return res
  return mapRelayPulseBoardPosts(res.value.boardPosts)
}

const pulseDataRuntimeMetricsQuery = graphql`
  query PulseDataRuntimeMetricsQuery {
    runtimeMetrics {
      __typename
      ... on RuntimeMetricsReady {
        observedAt
        windowMinutes
        bucketMinutes
        attributedEntries
        attributedReadings
        unattributedEntries
        runtimes {
          runtimeId
          entryCount
          readingCount
          errorCount
          totalInputTokens
          totalOutputTokens
          cachedInput {
            inputTokens
            cacheReadTokens
            sampleCount
          }
          totalCostUsd
          p50LatencyMs
          p95LatencyMs
          buckets {
            tsStart
            entryCount
            errorCount
            inputTokens
            outputTokens
            cacheReadTokens
            cachedInput {
              inputTokens
              cacheReadTokens
              sampleCount
            }
          }
        }
      }
      ... on RuntimeMetricsUnavailable {
        cause
      }
    }
  }
`

const pulseDataWorldMemoryQuery = graphql`
  query PulseDataWorldMemoryQuery {
    worldMemory {
      state
      digest {
        text
        wikiCount
        artifactCount
      }
      claims {
        claimId
      }
      conflicts {
        fromFactId
      }
    }
  }
`

function nonNegativeInt(val: unknown): number {
  return typeof val === 'number' && Number.isFinite(val) && val >= 0 ? Math.trunc(val) : 0
}

function countOrNull(val: unknown): number | null {
  return typeof val === 'number' && Number.isFinite(val) && val >= 0 ? Math.trunc(val) : null
}

function mapRelayPairedCacheInput(
  raw: {
    readonly inputTokens: number
    readonly cacheReadTokens: number
    readonly sampleCount: number
  } | null | undefined,
): PairedCacheInput | null {
  if (!raw) return null
  const input_tokens = countOrNull(raw.inputTokens)
  const cache_read_tokens = countOrNull(raw.cacheReadTokens)
  const sample_count = countOrNull(raw.sampleCount)
  if (input_tokens === null || cache_read_tokens === null || sample_count === null) return null
  return { input_tokens, cache_read_tokens, sample_count }
}

export function mapRelayRuntimeMetrics24h(
  obs: PulseDataRuntimeMetricsQuery$data['runtimeMetrics'] | null | undefined,
): Result<RuntimeMetrics24hSnapshot, ApiError> {
  if (!obs) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_runtime_metrics',
      message: 'Query.runtimeMetrics 응답이 비어 있습니다.',
      retryable: false,
    })
  }
  switch (obs.__typename) {
    case 'RuntimeMetricsReady': {
      if (!Array.isArray(obs.runtimes as unknown)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_runtime_metrics',
          message: 'Query.runtimeMetrics: runtimes 배열이 누락되었습니다.',
          retryable: false,
        })
      }
      const runtimes: RuntimeCallMetricRow[] = []
      for (const rt of obs.runtimes) {
        const runtimeId = asStr(rt.runtimeId)
        if (!runtimeId) continue
        const buckets: RuntimeMetricBucket[] = []
        if (Array.isArray(rt.buckets as unknown)) {
          for (const b of rt.buckets) {
            const ts_start = asNum(b.tsStart)
            if (ts_start === null) continue
            buckets.push({
              ts_start,
              entry_count: nonNegativeInt(b.entryCount),
              error_count: nonNegativeInt(b.errorCount),
              input_tokens: countOrNull(b.inputTokens),
              output_tokens: countOrNull(b.outputTokens),
              cache_read_tokens: countOrNull(b.cacheReadTokens),
              cached_input: mapRelayPairedCacheInput(b.cachedInput),
            })
          }
        }
        runtimes.push({
          runtime_id: runtimeId,
          entry_count: nonNegativeInt(rt.entryCount),
          reading_count: nonNegativeInt(rt.readingCount),
          error_count: nonNegativeInt(rt.errorCount),
          total_input_tokens: asNum(rt.totalInputTokens),
          total_output_tokens: asNum(rt.totalOutputTokens),
          cached_input: mapRelayPairedCacheInput(rt.cachedInput),
          total_cost_usd: asNum(rt.totalCostUsd),
          p50_latency_ms: asNum(rt.p50LatencyMs),
          p95_latency_ms: asNum(rt.p95LatencyMs),
          buckets,
        })
      }
      return ok({
        state: 'ready',
        windowMinutes: nonNegativeInt(obs.windowMinutes) || 1440,
        bucketMinutes: nonNegativeInt(obs.bucketMinutes),
        observedAt: asNum(obs.observedAt) ?? 0,
        attributedEntries: nonNegativeInt(obs.attributedEntries),
        attributedReadings: nonNegativeInt(obs.attributedReadings),
        unattributedEntries: nonNegativeInt(obs.unattributedEntries),
        runtimes,
      })
    }
    case 'RuntimeMetricsUnavailable': {
      switch (obs.cause) {
        case 'DIRECTORY_UNAVAILABLE':
          return ok({ state: 'unavailable', reason: 'directory_unavailable' })
        case 'FILES_UNREADABLE':
          return ok({ state: 'unavailable', reason: 'files_unreadable' })
        case 'ROWS_INVALID':
          return ok({ state: 'unavailable', reason: 'rows_invalid' })
        default: {
          const _: '%future added value' = obs.cause
          return err({
            kind: 'decode',
            status: 200,
            code: 'invalid_runtime_metrics',
            message: `Query.runtimeMetrics: 알 수 없는 RuntimeMetricsUnavailableCause: ${String(_)}`,
            retryable: false,
          })
        }
      }
    }
    default: {
      const _: '%other' = obs.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_runtime_metrics',
        message: `Query.runtimeMetrics: 알 수 없는 RuntimeMetricsObservation 분기: ${String(_)}`,
        retryable: false,
      })
    }
  }
}

async function fetchPulseRuntimeMetrics(
  signal: AbortSignal,
): Promise<Result<RuntimeMetrics24hSnapshot, ApiError>> {
  const res = await fetchRelayQuery<PulseDataRuntimeMetricsQuery>(
    pulseDataRuntimeMetricsQuery,
    {},
    { signal },
  )
  if (!res.ok) return res
  return mapRelayRuntimeMetrics24h(res.value.runtimeMetrics)
}

export function mapRelayPulseWorldMemory(
  wm: PulseDataWorldMemoryQuery$data['worldMemory'] | null | undefined,
): Result<PulseWorldMemoryDigest, ApiError> {
  if (!wm || !Array.isArray(wm.claims as unknown) || !Array.isArray(wm.conflicts as unknown)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_world_memory',
      message: 'Query.worldMemory 응답 형식이 잘못되었습니다.',
      retryable: false,
    })
  }
  let ledger_state: PulseWorldMemoryDigest['ledger_state']
  switch (wm.state) {
    case 'AVAILABLE':
      ledger_state = 'available'
      break
    case 'MISSING':
      ledger_state = 'missing'
      break
    default: {
      const _: '%future added value' = wm.state
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_world_memory',
        message: `Query.worldMemory: 알 수 없는 WorldMemoryState: ${String(_)}`,
        retryable: false,
      })
    }
  }
  const digest = ledger_state === 'available' ? wm.digest ?? null : null
  return ok({
    source: 'world_memory_db',
    ledger_state,
    claims_count: ledger_state === 'available' ? wm.claims.length : 0,
    facts_count: ledger_state === 'available' ? wm.claims.length : 0,
    conflicts_count: ledger_state === 'available' ? wm.conflicts.length : 0,
    briefing_status: digest ? 'current' : 'missing',
    briefing_text: digest ? asStr(digest.text) : null,
    wiki_count: ledger_state === 'available' ? (digest ? asNum(digest.wikiCount) ?? 0 : 0) : null,
    artifact_count: ledger_state === 'available' ? (digest ? asNum(digest.artifactCount) ?? 0 : 0) : null,
  })
}

async function fetchPulseWorldMemory(
  signal: AbortSignal,
): Promise<Result<PulseWorldMemoryDigest, ApiError>> {
  const res = await fetchRelayQuery<PulseDataWorldMemoryQuery>(
    pulseDataWorldMemoryQuery,
    {},
    { signal },
  )
  if (!res.ok) return res
  return mapRelayPulseWorldMemory(res.value.worldMemory)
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
  readonly runtimeResolved: Observed<RuntimeResolvedPayload>
  readonly runtimeAccounts: Observed<RuntimeAccountsPayload>
  readonly runtimeMetrics24h: Observed<RuntimeMetrics24hSnapshot>
  readonly approvals: Observed<readonly PulseApprovalItem[]>
  readonly asks: Observed<readonly PulseAskItem[]>
  readonly goals: Observed<PulseGoalsSnapshot>
  readonly board: Observed<readonly PulseBoardPost[]>
  readonly worldMemory: Observed<PulseWorldMemoryDigest>
  readonly candle: Observed<PulseCandleDigest>
}

export function readPulseBundle(): PulseLoadBundle {
  const canReadOperatorReads = canAccessAdmin(authSession.value)
  return {
    shell: resourceCache.observe<PulseShellSnapshot>(PULSE_CACHE_KEYS.shell).value,
    keepers: resourceCache.observe<readonly PulseKeeperRow[]>(PULSE_CACHE_KEYS.keepers).value,
    costs: resourceCache.observe<readonly PulseKeeperCostRow[]>(PULSE_CACHE_KEYS.costs).value,
    // Only the Quotas line reads the runtime document, and only for Admin.
    runtimeResolved: canReadOperatorReads
      ? resourceCache.observe<RuntimeResolvedPayload>(PULSE_CACHE_KEYS.runtimeResolved).value
      : observedAbsent<RuntimeResolvedPayload>('admin_locked'),
    runtimeAccounts: readRuntimeAccounts(),
    // As the usage tab reads it: a passing failure keeps the last day's cost.
    runtimeMetrics24h: canReadOperatorReads
      ? resourceCache.observeKeepingLastValue<RuntimeMetrics24hSnapshot>(PULSE_CACHE_KEYS.runtimeMetrics24h).value
      : observedAbsent<RuntimeMetrics24hSnapshot>('admin_locked'),
    approvals: resourceCache.observe<readonly PulseApprovalItem[]>(PULSE_CACHE_KEYS.approvals).value,
    asks: resourceCache.observe<readonly PulseAskItem[]>(PULSE_CACHE_KEYS.asks).value,
    goals: resourceCache.observe<PulseGoalsSnapshot>(PULSE_CACHE_KEYS.goals).value,
    board: resourceCache.observe<readonly PulseBoardPost[]>(PULSE_CACHE_KEYS.board).value,
    worldMemory: resourceCache.observe<PulseWorldMemoryDigest>(PULSE_CACHE_KEYS.worldMemory).value,
    candle: resourceCache.observe<PulseCandleDigest>(PULSE_CACHE_KEYS.candle).value,
  }
}

const PULSE_RESOURCE_TOPICS = {
  shell: ['keeper', 'keeper_row_changed', 'keeper_roster_changed', 'task', 'goal', 'goal_projection_changed', 'shell', 'runtime_resolved'],
  keepers: ['keeper', 'keeper_row_changed', 'keeper_roster_changed', 'keeper_turn_complete', 'provider_standing', 'keeper_turn', 'keeper_lifecycle'],
  costs: ['keeper_turn', 'keeper_turn_complete', 'cost'],
  runtimeResolved: RUNTIME_RESOLVED_TOPICS,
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

export const PULSE_TASK_LOOP_TOPICS: ReadonlySet<string> = new Set<string>(
  PULSE_RESOURCE_TOPICS.taskLoop,
)

export const PULSE_OBSERVER_TOPICS: ReadonlySet<string> = new Set<string>([
  ...PULSE_RESOURCE_TOPICS.shell,
  ...PULSE_RESOURCE_TOPICS.keepers,
  ...PULSE_RESOURCE_TOPICS.costs,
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

export async function loadPulseBundle(reason: FetchReason = 'mount'): Promise<void> {
  const cur = authSession.peek()
  if (!canAccessMemberWorkspace(cur)) return
  const canReadOperatorReads = canAccessAdmin(cur)

  const tasks = batch(() => [
    resourceCache.fetch<PulseShellSnapshot>(
      PULSE_CACHE_KEYS.shell,
      (signal) => wrapResult(fetchPulseShell(signal)),
      { ttlMs: 15_000, topics: PULSE_RESOURCE_TOPICS.shell, reason },
    ),
    resourceCache.fetch<readonly PulseKeeperRow[]>(
      PULSE_CACHE_KEYS.keepers,
      (signal) => wrapResult(fetchPulseKeepers(signal)),
      { ttlMs: 12_000, topics: PULSE_RESOURCE_TOPICS.keepers, reason, retainOnRetryableError: true },
    ),
    resourceCache.fetch<readonly PulseKeeperCostRow[]>(
      PULSE_CACHE_KEYS.costs,
      (signal) => wrapResult(fetchPulseKeeperCosts(signal)),
      { ttlMs: 30_000, topics: PULSE_RESOURCE_TOPICS.costs, reason, retainOnRetryableError: true },
    ),
    canReadOperatorReads
      ? resourceCache.fetch<RuntimeResolvedPayload>(
          PULSE_CACHE_KEYS.runtimeResolved,
          (signal) => wrapResult(loadRuntimeResolved(signal)),
          { ttlMs: 15_000, topics: PULSE_RESOURCE_TOPICS.runtimeResolved, reason, retainOnRetryableError: true },
        )
      : Promise.resolve(observedAbsent<RuntimeResolvedPayload>('admin_locked')),
    loadRuntimeAccounts(reason),
    canReadOperatorReads
      ? resourceCache.fetch<RuntimeMetrics24hSnapshot>(
          PULSE_CACHE_KEYS.runtimeMetrics24h,
          (signal) => wrapResult(fetchPulseRuntimeMetrics(signal)),
          { ttlMs: 30_000, topics: PULSE_RESOURCE_TOPICS.runtimeMetrics24h, reason },
        )
      : Promise.resolve(observedAbsent<RuntimeMetrics24hSnapshot>('admin_locked')),
    resourceCache.fetch<readonly PulseApprovalItem[]>(
      PULSE_CACHE_KEYS.approvals,
      (signal) => wrapResult(fetchPulseApprovals(signal)),
      { ttlMs: 10_000, topics: PULSE_RESOURCE_TOPICS.approvals, reason },
    ),
    resourceCache.fetch<readonly PulseAskItem[]>(
      PULSE_CACHE_KEYS.asks,
      (signal) => wrapResult(fetchPulseAsks(signal)),
      { ttlMs: 10_000, topics: PULSE_RESOURCE_TOPICS.asks, reason },
    ),
    resourceCache.fetch<PulseGoalsSnapshot>(
      PULSE_CACHE_KEYS.goals,
      (signal) => wrapResult(fetchPulseGoals(signal)),
      { ttlMs: 20_000, topics: PULSE_RESOURCE_TOPICS.goals, reason, retainOnRetryableError: true },
    ),
    resourceCache.fetch<readonly PulseBoardPost[]>(
      PULSE_CACHE_KEYS.board,
      (signal) => wrapResult(fetchPulseBoardPosts(signal)),
      { ttlMs: 20_000, topics: PULSE_RESOURCE_TOPICS.board, reason, retainOnRetryableError: true },
    ),
    resourceCache.fetch<PulseWorldMemoryDigest>(
      PULSE_CACHE_KEYS.worldMemory,
      (signal) => wrapResult(fetchPulseWorldMemory(signal)),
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
