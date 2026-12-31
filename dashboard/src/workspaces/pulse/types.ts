/**
 * Pulse Workspace wire models.
 */

import type { PulseDataBoardPostsQuery$data } from '../../__generated__/PulseDataBoardPostsQuery.graphql'
import type { DashboardShellGroup } from '../../types/keeper-group'
import type { KeeperGroupName } from '../../lib/keeper-group'
import type { Observed } from '../../core/resource-cache'
import type uPlot from 'uplot'
import type { KeeperAttention, SharedKeeperLaneFailure, SharedKeeperPathRest } from '../../api/keeper-diagnostics'
import type { ValidatedTurnSlot } from '../keepers/turn-context'

/** The run of failed turns behind a failing row. The server's durable store
 *  keeps `count` and not the start, so `since` is null for a streak restored
 *  when the Keeper was registered again, after a server or Keeper restart. A
 *  row's `failing_since` is a different reading: it also takes a heartbeat
 *  failure's start. */
export interface PulseTurnFailureStreak {
  readonly count: number
  readonly since: number | null
}

export interface PulseKeeperRow {
  readonly name: string
  readonly status: string
  readonly phase: string
  readonly health: string
  readonly paused: boolean
  readonly keepalive_running: boolean
  /** Only its file was written: it has never started. */
  readonly declared_only?: true
  /** The model order it goes by, or the runtime a person picked. */
  readonly runtime_id: string | null
  readonly sandbox_profile: string | null
  readonly context_ratio: number | null
  readonly context_tokens: number | null
  readonly context_max: number | null
  readonly context_provenance?: 'measured' | 'estimated' | 'unavailable' | null
  readonly estimated_context_ratio?: number | null
  readonly context_unavailable_reason: string | null
  readonly next_action: string | null
  /** The one fault verdict every Keeper surface shows. */
  readonly attention: KeeperAttention
  readonly runtime_blocker_summary: string | null
  readonly runtime_blocker_signature?: string | null
  readonly runtime_path_rest?: SharedKeeperPathRest | null
  readonly operator_disposition?: string | null
  readonly operator_disposition_reason?: string | null
  readonly failing_since?: number | null
  readonly turn_failure_streak?: PulseTurnFailureStreak | null
  readonly runtime_lane_failures?: readonly SharedKeeperLaneFailure[]
  readonly last_failure: { readonly cause: string; readonly at_unix: number | null } | null
  readonly recent_turns: { readonly known_since: number; readonly slots: readonly ValidatedTurnSlot[] } | null
  readonly directory_issue?: string | null
  /** Why the server did not start it, when it tried. */
  readonly boot_refusal: string | null
}

export interface PulseTurnCoverage {
  readonly asOf: number
  readonly windowStart: number
  readonly targetKeepers: number
  readonly invalidDeclarations: number
  readonly observedKeepers: number
  readonly completeKeepers: number
  readonly latestKnownSince: number | null
  readonly observedTurns: number | null
}

export interface PulseShellSnapshot {
  readonly generated_at: string | null
  readonly project: string | null
  readonly version: string | null
  readonly configured_keepers: number | null
  readonly scorecard: {
    readonly tasks_done_24h: number | null
    readonly tasks_awaiting_verification: number | null
    readonly tasks_in_progress: number | null
    /** Tasks whose latest verdict is a rejection the producer has not
     *  answered, and when the oldest of those rejections was committed. */
    readonly unanswered_rejections: number | null
    readonly oldest_unanswered_rejection_at: string | null
    readonly turns_24h: number | null
    readonly turns_coverage: PulseTurnCoverage | null
    readonly verifications_passed_24h: number | null
    readonly verifications_rejected_24h: number | null
  }
  readonly groups: readonly DashboardShellGroup[] | null
}

export interface PulseKeeperCostRow {
  readonly keeper_name: string
  /** Some or all of the Keeper's turn records could not be read, so the sums
   *  leave them out. */
  readonly records_missing: boolean
  readonly total_cost_usd: number | null
  readonly cost_reported_samples: number
  readonly cost_unreported_samples: number
  readonly total_tokens: number | null
  readonly sample_count: number
}

export type PulseGoalTaskCounts =
  | {
      readonly kind: 'counted'
      readonly total: number
      readonly done: number
      readonly awaiting_verification: number
    }
  | { readonly kind: 'uncounted'; readonly detail: string }

export interface PulseGoalSummary {
  readonly id: string
  readonly title: string
  /** `null` when the server sent no phase: shown as unknown, never guessed. */
  readonly phase: string | null
  readonly task_counts: PulseGoalTaskCounts
  /** Pending approvals on this goal and every sub-goal below it. */
  readonly pending_approval_count: number
  readonly sub_goal_count: number
  readonly verification_status: string | null
  readonly linked_keeper_names: readonly string[]
  readonly updated_at: string | null
}

export type PulseGoalsSnapshot =
  | {
      readonly state: 'ready'
      readonly goals: readonly PulseGoalSummary[]
      /** `summary.pending_approvals`; `null` when the summary did not carry it. */
      readonly pending_approval_total: number | null
    }
  | {
      /** The pending-approval queue could not be read, so the goal tree was not built. */
      readonly state: 'approval_queue_unavailable'
      readonly title: string
      readonly detail: string
    }

export type PulseBoardPost = PulseDataBoardPostsQuery$data['boardPosts']['edges'][number]['node']

export interface PulseBoard {
  readonly posts: readonly PulseBoardPost[]
  /** What the server could not read of the Board, in words. */
  readonly unread: string | null
}

export interface PulseWorldMemory {
  readonly claims: number
  readonly conflicts: number
  /** The summary of the shared memory counts the Wiki's pages. `undefined` until there is one. */
  readonly wikiPages: number | undefined
}

export interface PulseCandleDigest {
  readonly ledger_state: 'missing' | 'present'
  readonly total_events: number
  readonly policy_configuration: 'off' | 'disabled' | 'enabled'
  readonly disabled_reason: string | null
  readonly pricing_mode: string
  readonly half_life_hours: number | null
  readonly issued_milli: string
  readonly burned_milli: string
  readonly circulating_milli: string
  readonly active_keepers: number
}

export interface PulseKpiCard {
  readonly id: 'active_keepers' | 'tasks_24h' | 'turns_24h'
  readonly label: string
  readonly value: Observed<string>
  readonly exactTooltip: string | null
  readonly secondary: string | null
  readonly tone: 'default' | 'ok' | 'warn' | 'bad' | 'brass'
  readonly route: string
}

export type AttentionSeverity = 'critical' | 'warn' | 'info'

/** What several rows have in common, so the queue can show them as one.
 *  `key` is equal for rows with the same cause; `label` names that cause. */
export interface AttentionCause {
  readonly key: string
  readonly label: string
}

interface PulseAttentionRow {
  readonly id: string
  readonly severity: AttentionSeverity
  /** The Keeper the row is about; `null` for a row that names none: an
   *  installed Add-on's question, a Goal waiting for its completion to be
   *  confirmed, or a verification request, whose submitter can be a session
   *  that is not a Keeper. */
  readonly keeper: string | null
  readonly title: string
  readonly detail: string
  /** When the row began to wait or to fail, in unix seconds; `null` when unknown.
   *  The instant and not an age: an age is true only at the moment it is computed. */
  readonly sinceSec: number | null
  /** When the wait times out, in unix seconds; `null` when unknown. */
  readonly expiresAtSec: number | null
  /** The cause the row shares with others; `null` when the row stands alone. */
  readonly cause: AttentionCause | null
  readonly route: string
}

/** A row of the queue, with the record the preview shows. */
export type PulseAttentionItem = PulseAttentionRow & (
  | { readonly kind: 'keeper_failure'; readonly raw: PulseKeeperRow }
  | {
      readonly kind: 'approval' | 'ask' | 'addon_ask' | 'gate' | 'goal_confirmation' | 'verification' | 'unanswered_rejection' | 'model_settings'
      readonly raw: unknown
    }
)

export interface PulseFleetGroup {
  readonly group: KeeperGroupName | undefined
  readonly keepers: readonly PulseKeeperRow[]
  /** Members that are on, whether or not they run a turn now. */
  readonly onCount: number
  readonly failingCount: number
  readonly restingCount?: number
  readonly turnsInWindow: number | null
  readonly observedTurns: number | null
  readonly completeKeepers: number
  readonly targetKeepers: number
  readonly okTurnsInWindow: number
  readonly restedTurnsInWindow: number
  readonly failedTurnsInWindow: number
  readonly sparklineData: uPlot.AlignedData
  readonly window: '24h'
}

export interface PulseHandoffItem {
  readonly id: string
  readonly fromKeeper: string
  readonly toKeepers: readonly string[]
  readonly kind: 'handoff' | 'succession' | 'collab'
  readonly title: string
  readonly replyCount: number
  readonly route: string
}
