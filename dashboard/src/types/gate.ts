// --- Gate / HITL ---

import type { KeeperResolvedApprovalDecision } from '../lib/keeper-approval-decision'
export type { KeeperResolvedApprovalDecision } from '../lib/keeper-approval-decision'

export type GateDecisionSource = 'always_allowed' | 'auto_judge' | 'human_operator'
export type GateJudgment = 'approve' | 'deny' | 'require_human'

export type KeeperApprovalAuditEvent =
  | 'pending'
  | 'resolved'
  | 'summary_updated'
  | 'rule_created'
  | 'rule_renewed'
  | 'rule_deleted'
  | 'grant_consumed'
  | 'grant_closed_unused'
  | 'gate_allowed'
  | 'gate_exact_rule_expired'
  | 'gate_exact_rule_store_degraded'
  | 'gate_grant_unavailable'
  | 'auto_judge_operator_retry_started'
  | 'auto_judge_block_observation_superseded'
  | 'auto_judge_restart_worker_recovered'
  | 'auto_judge_restart_judgment_recovered'

export type KeeperApprovalAuditReceipt =
  | {
      event: KeeperApprovalAuditEvent
      recorded: true
      cleanup_failure?: {
        stage: 'append_cleanup'
        detail: string
      }
    }
  | {
      event: KeeperApprovalAuditEvent
      recorded: false
      stage: 'store_create' | 'append'
      detail: string
    }

/** LLM-generated operator briefing attached to a pending approval by the HITL
 *  context-summary worker (`hitl_summary_worker.ml`). Mirrors
 *  `keeper_approval_queue_rules_types.ml:hitl_context_summary`. */
export interface HitlContextSummary {
  summary_version: number
  generated_at: string | null
  model_run_id: string | null
  context_summary: string
  key_questions: string[]
  judgment: GateJudgment
  rationale: string
}

/** Discriminated union mirroring the backend `summary_status` variant
 *  (`keeper_approval_queue_rules_types.ml:summary_status`). `available` carries
 *  the briefing the operator reads before deciding; `pending`/`failed` are
 *  in-flight/error states worth surfacing rather than hiding. */
export type HitlSummaryStatus =
  | { status: 'not_requested' }
  | { status: 'pending' }
  | { status: 'available'; summary: HitlContextSummary }
  | { status: 'failed'; reason: string }

export type KeeperExactAttemptStatus =
  | 'dispatch_uncertain'
  | 'released_before_dispatch'
  | 'released_recovery_required'
  | 'quarantined'
  | 'restart_quarantined'
  | 'completed'

export type KeeperExactAttemptQuarantineCause =
  | 'flow_execution_failed'
  | 'cancellation'
  | 'attempt_replay'
  | 'domain_invalid_output'
  | 'terminal_persistence_failure'

export type KeeperExactAttemptState =
  | { state: 'unbound' }
  | {
      state: 'bound'
      approval_id: string
      input_hash: string
      sequence: number
      slot_id: string
      call_id: string
      plan_fingerprint: string
      request_body_sha256: string
      status: KeeperExactAttemptStatus
      quarantine_cause: KeeperExactAttemptQuarantineCause | null
    }

export type KeeperSummaryAttemptDisposition =
  | { code: 'ready' }
  | { code: 'in_flight' }
  | { code: 'settled' }
  | { code: 'identity_unbound'; operator_detail: string }
  | { code: 'persistence_uncertain'; operator_detail: string }
  | {
      code: 'pre_worker_unavailable'
      reason_code: 'auto_judge_unavailable' | 'mode_state_invalid' | 'start_reserved'
      operator_detail: string
    }

export type KeeperBlockedSummaryAttemptDisposition = Extract<
  KeeperSummaryAttemptDisposition,
  { code: 'identity_unbound' | 'persistence_uncertain' | 'pre_worker_unavailable' }
>

export interface KeeperAutoJudgeRearmExpectation {
  input_hash: string
  sequence: number
  exact_attempt: KeeperExactAttemptState
  summary_attempt_disposition: KeeperBlockedSummaryAttemptDisposition
}

export type ApprovalQueuePhase = 'queued' | 'judging' | 'human_required' | 'blocked'

export type KeeperApprovalOrigin =
  | { source: { kind: 'no_admitted_source' }; turn_ref: null }
  | {
      source:
        | { kind: 'direct_operation'; operation_id: string }
        | {
            kind: 'admitted_sources'
            sources: Array<{ snapshot_ref: string; admitted_revision: string; board_post_id: string | null }>
          }
      turn_ref: string
    }

/** Exact reply authority from Keeper_continuation_channel, not a display surface reference (Surface_ref). */
export type KeeperApprovalContinuationChannel =
  | { kind: 'dashboard'; thread_id: string }
  | { kind: 'discord'; channel_id: string; user_id: string; guild_id?: string; parent_channel_id?: string; thread_id?: string; reply_to_message_id?: string }
  | { kind: 'slack'; channel_id: string; user_id: string; team_id?: string; thread_ts?: string; direct_messages_team_id?: string; sender_team_id?: string }
  | { kind: 'telegram'; bot_user_id: string; chat_id: string; user_id: string; direct_messages_topic_id?: string; message_thread_id?: number; reply_to_message_id?: number }
  | { kind: 'imessage'; chat_identifier: string; user_id: string; chat_guid?: string }
  | { kind: 'gate'; channel: string; user_id: string; workspace_id?: string; conversation_id?: string }
  | { kind: 'keeper'; keeper_name: string }
  | { kind: 'unrouted'; reason: string }

/** Why a patch's tool cable left the call to a person. */
export type KeeperApprovalCableHandover =
  | { kind: 'patches_unread' }
  | { kind: 'judge_asks'; patch_id: string; judge_id: string; note: string }

export interface KeeperApprovalQueueItem {
  origin: KeeperApprovalOrigin
  continuation_channel: KeeperApprovalContinuationChannel
  id: string
  keeper_name: string
  tool_name: string
  input_hash: string
  sequence: number
  requested_at?: string | null
  waiting_s?: number
  turn_id?: number | null
  task_id?: string | null
  goal_id?: string | null
  cable_handover?: KeeperApprovalCableHandover | null
  /** The whole input with its secret values masked by the server. */
  input?: unknown
  input_preview?: string | null
  input_masked?: boolean
  /** The JSON text of the unmasked input, for one who decides the request.
   *  Null when nothing is masked, or when the reader does not decide it. */
  original_input: string | null
  phase: ApprovalQueuePhase
  summary_status: HitlSummaryStatus
  exact_attempt: KeeperExactAttemptState
  summary_attempt_disposition: KeeperSummaryAttemptDisposition
}

export interface KeeperResolvedApprovalItem {
  id: string
  keeper_name: string
  tool_name: string
  decision: KeeperResolvedApprovalDecision
  decision_raw: string
  decision_reason: string | null
  resolved_at: string
  turn_id: number | null
  task_id: string | null
  goal_id: string | null
  actor: string | null
  decision_source: GateDecisionSource
  summary_status: HitlSummaryStatus
  exact_attempt: KeeperExactAttemptState
}

/** Which exact-output lane serves Gate Auto Judge. Slot order is Agent Core failover
 *  order: the first slot is the model that actually judges. */
export type GateJudgeLane =
  | { status: 'available'; lane_id: string; slots: readonly string[] }
  | { status: 'unavailable'; lane_id: string; reason: string }

export interface KeeperApprovalRule {
  id: string
  keeper_name: string
  tool_name: string
  request_fingerprint: string
  created_at: number
  created_by: string
  source_approval_id: string
  expires_at: number | null
}

export type GateMode = 'manual' | 'auto_judge' | 'always_allow'
