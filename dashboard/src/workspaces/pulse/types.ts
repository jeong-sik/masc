/**
 * Pulse Workspace wire models.
 */

import type { DashboardShellGroup } from '../../types/dashboard-execution'
import type { KeeperGroupName } from '../../lib/keeper-group'
import type { Observed } from '../../core/resource-cache'
import type uPlot from 'uplot'
import type { KeeperAttention } from '../../api/keeper-diagnostics'

export interface PulseTurnSlot {
  readonly starts_at: number
  readonly ok: number
  readonly rested: number
  readonly failed: number
  readonly scheduled: number
  readonly reacted: number
  readonly chat: number
  readonly own: number
  readonly unknown: number
}

export interface PulseKeeperPathRest {
  readonly status: 'serving' | 'resting'
  readonly runtime_id: string | null
  readonly release_at: string | null
  readonly release_basis: string | null
}

export interface PulseKeeperLaneFailure {
  readonly runtime_id: string | null
  readonly summary: string
  readonly fault_kind: string | null
  readonly attempt?: number | null
  readonly dispatch?: string | null
  readonly failure_kind?: string | null
  readonly failure_detail?: string | null
  readonly provider?: string | null
  readonly network_kind?: string | null
}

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
  readonly runtime_id: string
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
  readonly runtime_blocker_class?: string | null
  readonly runtime_path_rest?: PulseKeeperPathRest | null
  readonly operator_disposition?: string | null
  readonly operator_disposition_reason?: string | null
  readonly failing_since?: number | null
  readonly turn_failure_streak?: PulseTurnFailureStreak | null
  readonly runtime_lane_failures?: readonly PulseKeeperLaneFailure[]
  readonly last_failure: { readonly cause: string; readonly at_unix: number | null } | null
  readonly recent_turns: { readonly known_since: number; readonly slots: readonly PulseTurnSlot[] } | null
  readonly candle_balance_milli: string | number | null
  readonly directory_issue?: string | null
}

export interface PulseShellSnapshot {
  readonly generated_at: string | null
  readonly project: string | null
  readonly version: string | null
  readonly counts: {
    readonly agents: number | null
    readonly tasks: number | null
    readonly tasks_done_24h: number | null
    readonly keepers: number | null
    readonly configured_keepers: number | null
    readonly total_runtimes: number | null
  }
  readonly scorecard: {
    readonly tasks_done_24h: number | null
    readonly tasks_awaiting_verification: number | null
    readonly tasks_in_progress: number | null
    /** Tasks whose latest verdict is a rejection the producer has not
     *  answered, and when the oldest of those rejections was committed. */
    readonly unanswered_rejections: number | null
    readonly oldest_unanswered_rejection_at: string | null
    readonly turns_24h: number | null
    readonly verifications_passed_24h: number | null
    readonly verifications_rejected_24h: number | null
    readonly goals_completed_24h: number | null
  }
  readonly groups: readonly DashboardShellGroup[]
}

export interface PulseKeeperCostRow {
  readonly keeper_name: string
  readonly total_cost_usd: number | null
  readonly cost_reported_samples: number
  readonly cost_unreported_samples: number
  readonly total_tokens: number | null
  readonly sample_count: number
}

export interface PulseApprovalItem {
  readonly approval_id: string
  readonly keeper: string
  readonly tool_call_id: string
  readonly tool: string
  readonly question: string
  /** Why the call was held for approval; `null` when the server sent none. */
  readonly because: string | null
  readonly asked_at: number | null
  /** Seconds after `asked_at` the wait times out; `null` when not sent. */
  readonly timeout_sec: number | null
}

export interface PulseAskItem {
  readonly ask_id: string
  readonly keeper: string
  readonly summary: string
  readonly created_at: number | null
  readonly question_count: number
}

export interface PulseGoalSummary {
  readonly id: string
  readonly title: string
  /** `null` when the server sent no phase: shown as unknown, never guessed. */
  readonly phase: string | null
  readonly task_count: number
  readonly task_done_count: number
  readonly awaiting_verification_count: number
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

export interface PulseBoardPost {
  readonly id: string
  readonly title: string
  readonly body: string
  readonly author: string
  readonly hearth: string | null
  readonly created_at: string | null
  readonly reply_count: number
  readonly mentions: readonly string[]
  readonly succession_parent_id: string | null
}

export interface PulseWorldMemoryDigest {
  readonly source: string | null
  readonly ledger_state: 'available' | 'missing'
  readonly claims_count: number
  readonly facts_count: number
  readonly conflicts_count: number
  readonly briefing_status: string
  readonly briefing_text: string | null
  readonly wiki_count: number | null
  readonly artifact_count: number | null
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

export interface PulseAttentionItem {
  readonly id: string
  readonly kind: 'approval' | 'ask' | 'keeper_failure' | 'gate' | 'goal_confirmation' | 'verification' | 'unanswered_rejection'
  readonly severity: AttentionSeverity
  /** The Keeper the row is about; `null` for a row that names none: a Goal
   *  waiting for its completion to be confirmed, or a verification request,
   *  whose submitter can be a session that is not a Keeper. */
  readonly keeper: string | null
  readonly title: string
  readonly detail: string
  /** When the row began to wait or to fail, in unix seconds; `null` when unknown.
   *  The instant and not an age: an age is true only at the moment it is computed. */
  readonly sinceSec: number | null
  /** When the wait times out, in unix seconds; `null` when unknown. */
  readonly expiresAtSec: number | null
  readonly route: string
  readonly raw: unknown
}

export interface PulseFleetGroup {
  readonly group: KeeperGroupName | undefined
  readonly keepers: readonly PulseKeeperRow[]
  readonly activeCount: number
  readonly failingCount: number
  readonly restingCount?: number
  readonly turnsInWindow: number
  readonly okTurnsInWindow?: number
  readonly restedTurnsInWindow?: number
  readonly failedTurnsInWindow?: number
  readonly sparklineData: uPlot.AlignedData
  readonly window: '24h'
}

export interface PulseHandoffItem {
  readonly id: string
  readonly fromKeeper: string
  readonly toKeepers: readonly string[]
  readonly kind: 'handoff' | 'succession' | 'collab'
  readonly title: string
  readonly hearth: string | null
  readonly replyCount: number
  readonly createdAt: string | null
  readonly route: string
}
