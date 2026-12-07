// MASC Dashboard — Core entity types (Task, Board, Keeper runtime, Goal proof, Chart)

// --- Core entities ---

export interface Task {
  /** Summary rows require a detail read before rendering complete task fields. */
  detail_level?: 'summary' | 'full'
  description_revision?: string
  id: string
  title: string
  goal_id?: string | null
  status?: 'todo' | 'in_progress' | 'claimed' | 'awaiting_verification' | 'done' | 'cancelled' | 'blocked' | 'paused' | 'unknown'
  status_raw?: string | null
  priority?: number
  assignee?: string
  description?: string
  created_at?: string
  updated_at?: string
  completed_at?: string
  /** Present only for status=cancelled; the API flattens it out of the task
   *  status. `assignee` is null on a cancelled task because the status no
   *  longer carries one, so this is the only actor the row can name. */
  cancelled_by?: string | null
  /** Stated reason for a terminal transition, flattened out of the task status
   *  alongside `cancelled_by`. Distinct from `handoff_context.reason`, which is
   *  a working note the assignee left and is usually absent on a plain cancel. */
  reason?: string | null
  predecessor_task_id?: string | null
  contract?: TaskContract | null
  handoff_context?: TaskHandoffContext | null
  /** True when the server holds a handoff it cannot decode and sends it back
   *  unchanged (#38219). `handoff_context` is then null: the note exists but
   *  cannot be read, which differs from a Task nobody left a note on. */
  handoff_context_unreadable?: boolean
  execution_links?: TaskExecutionLinks | null
}

interface TaskExecutionLinks {
  operation_id?: string | null
  session_id?: string | null
}

interface TaskContract {
  completion_contract?: string[]
  required_evidence?: string[]
  inspect_gate_evidence?: string[]
  verify_gate_evidence?: string[]
}

interface TaskHandoffContext {
  summary: string
  reason?: string | null
  next_step?: string | null
  failure_mode?: string | null
  evidence_refs?: string[]
  updated_at?: string | null
  updated_by?: string | null
}

// --- Board ---

/** Decoded Board attachment written through the typed post argument. */
export type BoardAttachmentKind =
  | 'image' | 'video' | 'youtube' | 'external_link'
  | 'file' | 'audio' | 'score' | 'midi'

export type BoardAttachmentSource =
  | { kind: 'url'; url: string; name?: string; sizeBytes?: number; width?: number | null; height?: number | null }
  | { kind: 'artifact'; sha256: string; bytes: number; mime: string; name?: string }

/** `source.name` is the entry's optional display label (the original file name). */
export interface BoardAttachment {
  kind: BoardAttachmentKind
  source: BoardAttachmentSource
}

/**
 * Decode result for one raw `meta.attachments` entry. Entries that fail the
 * typed wire contract are kept as `{ ok: false }` so surfaces render an
 * explicit failure card instead of silently skipping them.
 */
export type BoardAttachmentDecode =
  | { ok: true; attachment: BoardAttachment }
  | { ok: false; raw: unknown }

// --- Keeper runtime ---

export const KEEPER_RUNTIME_BLOCKER_CLASSES = [
  'heartbeat_failures',
  'turn_failures',
  'runtime_exhausted',
  'provider_runtime_error',
  'official_client_recovery_required',
  'turn_configuration_error',
  'fiber_unresolved',
  'exception',
  'operator_interrupt',
] as const

export type KeeperRuntimeBlockerClass = (typeof KEEPER_RUNTIME_BLOCKER_CLASSES)[number]

// Wire emit: `lib/keeper/keeper_status_bridge.ml` —
//   `pause_state = if meta.paused then "paused" else "active"`.
// Closed 2-arm; the previous `| string` catch-all hid the fact that
// the wire vocabulary is exhaustive and let unmapped values flow
// silently through narrowing.
export type KeeperPauseState = 'active' | 'paused'

export type KeeperRuntimeBlockerState = 'clear' | 'blocked'

export type StopCauseSource =
  | 'runtime_blocker_class'
  | 'terminal_reason_code'
  | 'stop_reason'
  | 'error_kind'
  | 'attention_reason'

export interface StopCause {
  code: string
  source: StopCauseSource
  label: string
  summary?: string | null
  severity?: string | null
  next_action?: string | null
}

export interface KeeperTrustLatestEvent {
  kind: string
  ts: string
  ts_unix?: number | null
  keeper_turn_id?: number | null
  task_id?: string | null
  goal_ids?: string[]
  title: string
  summary: string
  severity: 'ok' | 'warn' | 'bad'
  next_human_action?: string | null
  // Trace id for deep-linking the causal event to its distributed trace.
  trace_id?: string | null
}

export interface KeeperTrustApprovalPendingFirst {
  id?: string | null
  tool_name?: string | null
  task_id?: string | null
  blocker_class?: string | null
}

export interface KeeperTrustApprovalState {
  state?: string | null
  summary?: string | null
  pending_count?: number | null
  pending_first?: KeeperTrustApprovalPendingFirst | null
  // ISO8601 timestamp of the last approval-audit event.
  latest_event_at?: string | null
}

export interface KeeperTrustExecutionSummary {
  runtime_lane_observation?: import('../lib/keeper-runtime-walk').RuntimeLaneObservation | null
  provider_attempt_count?: number | null
  provider_fallback_applied?: boolean | null
  provider_selected_model?: string | null
  runtime_outcome?: string | null
  sandbox_summary?: string | null
  sandbox_root?: string | null
  completion_observation_summary?: string | null
  latest_receipt_at?: string | null
}

export interface KeeperTrustTerminalReason {
  code?: string | null
  source?: string | null
  severity?: 'ok' | 'warn' | 'bad' | null
  summary?: string | null
  next_action?: string | null
}

// The values Keeper_trust_disposition.to_wire sends, in its declaration
// order. test_keeper_trust_disposition checks this against
// api/fixtures/trust-dispositions.json.
export const TRUST_DISPOSITIONS = ['Pass', 'Alert', 'Blocked', 'Degraded'] as const

export type TrustDisposition = (typeof TRUST_DISPOSITIONS)[number]

export interface GoalProofCriterion {
  revision: string
  title: string
  measure: import("../api/goal-measure").GoalMeasure
  procedure: string
}

export type GoalProofCompletion =
  | { state: 'idle' }
  | { state: 'pending'; criterion: GoalProofCriterion; requestId: string; requestedAt: string }
  | ({ criterion: GoalProofCriterion; requestId: string; runId: string;
       evidence: string; recordedAt: string; actor: string } &
       ({ state: 'proven'; confirmation?: { operatorId: string; confirmedAt: string } } | { state: 'refuted'; reason: string }))

export type GoalConfirmationTiming =
  | { stage: 'awaiting_operator'; creationToProofSeconds: number | null; provenAt: string | null }
  | { stage: 'confirmed'; creationToProofSeconds: number | null; proofToConfirmationSeconds: number | null }

export type GoalProof =
  | { state: 'current'; completion: GoalProofCompletion; timing?: GoalConfirmationTiming }
  | { state: 'stale'; historical: Exclude<GoalProofCompletion, { state: 'idle' }> }
  | { state: 'unreadable'; detail: string }

// --- Keeper ---

// Exactly what Keeper_status_runtime.keeper_health_to_string serializes.
type KeeperHealthState = 'healthy' | 'idle' | 'failing' | 'offline'

// Exactly what Keeper_status_runtime.keeper_quiet_reason serializes.
type KeeperQuietReason =
  | 'disabled'
  | 'not_running'
  | 'startup'
  | 'never_started'

// Exactly what Keeper_status_runtime.keeper_next_action_path serializes.
type KeeperNextActionPath =
  | 'recover'
  | 'probe'
  | 'direct_message'

type KeeperReplyStatus =
  | 'never'
  | 'awaiting_reply'
  | 'delivered'
  | 'fresh'
  | 'stale'
  | 'error'
  | 'unknown'

export interface KeeperDiagnostic {
  health_state: KeeperHealthState
  quiet_reason?: KeeperQuietReason | null
  next_action_path: KeeperNextActionPath
  last_reply_status: KeeperReplyStatus
  last_reply_at?: string | null
  last_reply_preview?: string | null
  last_error?: string | null
  recoverable?: boolean
  summary?: string
  keepalive_running?: boolean
}

// --- Chart block (parsed from a ```chart fence by structured-chart.ts) ---

export type ChatChartSeries = { label: string; color?: string; values: number[] }
export type ChatChartBlock = {
  t: 'chart'
  chartType?: 'line' | 'bar' | 'area' | 'pie'
  title: string
  series: ChatChartSeries[]
  labels?: string[]
  xLabel?: string
  yLabel?: string
  yMax?: number
}

// Backend SSOT: `Keeper_status_runtime.pipeline_stage_of_phase`
// (lib/keeper/keeper_status_runtime.ml) deterministic mapping from
// the KeeperPhase lifecycle. Emits the closed set below;
// values; `unknown` is a dashboard-side marker for missing data
// (`asString(row.pipeline_stage) ?? 'unknown'`). Removed legacy
// `thinking` / `tool_use` (= trajectory content_type, never
// pipeline_stage) and `scheduled_autonomous` (= turn channel, never
// pipeline_stage).
export type PipelineStage =
  | 'idle'
  | 'offline'
  | 'draining'
  | 'paused'
  | 'crashed'
  | 'restarting'
  | 'unknown'

export type KeeperPhase =
  | 'Offline'
  | 'Running'
  | 'Draining'
  | 'Paused'
  | 'Stopped'
  | 'Crashed'
  | 'Restarting'

export const KEEPER_AUTOBOOT_EXCLUSION_REASONS = [
  'declarative_autoboot_disabled',
  'paused',
  'autoboot_disabled',
] as const

export type KeeperAutobootExclusionReason =
  typeof KEEPER_AUTOBOOT_EXCLUSION_REASONS[number]

export type KeeperProfileConfigErrorKind =
  | 'read_error'
  | 'parse_error'
  | 'profile_error'
  | 'invalid_name'
  | 'unknown'

export interface KeeperProfileConfigError {
  keeper: string
  keeper_path: string
  failing_path: string
  kind: KeeperProfileConfigErrorKind
  reported_kind?: string | null
  detail: string
  terminal_reason: 'config_invalid'
  next_action: 'fix_keeper_toml_config'
}

export interface KeeperLastTurnUsage {
  input_tokens: number
  output_tokens: number
  total_tokens: number
  observed_at: string | null
  source: 'keeper_runtime_usage'
}

// Mirrors the closed reason set in
// lib/keeper/keeper_context_observation_projection.ml — extend both together.
export const KEEPER_CONTEXT_NOT_OBSERVED_REASONS = [
  'context_measurement_missing',
  'turn_record_undecodable',
  'turn_record_read_failed',
  'turn_record_without_usage',
  'turn_record_trace_mismatch',
  'conversation_cumulative_usage',
  'turn_total_usage',
  'usage_scope_unavailable',
  'context_tokens_exceed_window',
  'context_input_estimate',
  'input_provenance_unavailable',
] as const

export type KeeperContextNotObservedReason =
  (typeof KEEPER_CONTEXT_NOT_OBSERVED_REASONS)[number]

interface KeeperContextUsageEvidence {
  raw_input_tokens: number | null
  context_window: number | null
}

export type KeeperContextMetricsUnavailable =
  | {
      kind: 'not_observed'
      reason: Exclude<KeeperContextNotObservedReason,
        'conversation_cumulative_usage' | 'turn_total_usage' | 'usage_scope_unavailable'
        | 'context_tokens_exceed_window' | 'context_input_estimate' | 'input_provenance_unavailable'>
    }
  | ({
      kind: 'not_observed'
      reason: 'conversation_cumulative_usage'
      usage_scope: 'conversation_cumulative'
    } & KeeperContextUsageEvidence)
  | ({
      kind: 'not_observed'
      reason: 'turn_total_usage'
      usage_scope: 'turn_total'
    } & KeeperContextUsageEvidence)
  | ({
      kind: 'not_observed'
      reason: 'usage_scope_unavailable'
      usage_scope: 'unavailable'
    } & KeeperContextUsageEvidence)
  | {
      kind: 'not_observed'
      reason: 'context_tokens_exceed_window'
      usage_scope: 'per_request'
      raw_input_tokens: number
      context_window: number
    }
  | ({
      kind: 'not_observed'
      reason: 'context_input_estimate' | 'input_provenance_unavailable'
      usage_scope: 'per_request'
    } & KeeperContextUsageEvidence)
  | {
      kind: 'invalid_payload'
      reported_kind: string | null
      reported_reason: string | null
    }

/** The sandbox profile a keeper runs under.
 *
 *  Mirrors the runtime's closed set (`lib/config/keeper_sandbox_config.ml`:
 *  `Docker | Micro_vm | Remote_ssh` rendered as `docker` / `microvm` /
 *  `remote_ssh`). The runtime parses anything outside the set to `None`, so a
 *  value this union does not name is unknown here too — never a default.
 *
 *  SSOT contract: a member added to this union must also be added to
 *  {@link SANDBOX_PROFILE_COVERAGE}, the set {@link toSandboxProfile}
 *  accepts. Omitting it fails to typecheck. The OCaml half cannot be checked from here; the file
 *  named above is the only link, and adding a variant there means editing this
 *  union by hand. */
export type SandboxProfile = 'docker' | 'microvm' | 'remote_ssh'

/** Every {@link SandboxProfile} member, once.
 *  `satisfies Record<SandboxProfile, true>` rejects both directions of drift:
 *  a missing key is an unsatisfied constraint, an extra key is an excess
 *  property. */
export const SANDBOX_PROFILE_COVERAGE = {
  docker: true,
  microvm: true,
  remote_ssh: true,
} as const satisfies Record<SandboxProfile, true>

/** Reads a server-supplied string as a {@link SandboxProfile}, applying the
 *  same trim and lowercase the runtime applies in
 *  `keeper_sandbox_config.sandbox_profile_of_string`. Returns `null` for
 *  anything outside the set, including `undefined`, `''` and profiles the
 *  runtime once had: an unreadable profile stays unreadable rather than
 *  collapsing onto a member. */
export function toSandboxProfile(raw: string | null | undefined): SandboxProfile | null {
  if (raw === null || raw === undefined) return null
  const normalized = raw.trim().toLowerCase()
  if (!Object.prototype.hasOwnProperty.call(SANDBOX_PROFILE_COVERAGE, normalized)) return null
  return normalized as SandboxProfile
}

export type KeeperRuntimeAssignmentState =
  | { state: 'missing' }
  | { state: 'assigned'; runtime_id: string }

export type KeeperRuntimeAssignmentRevision =
  | { state: 'runtime_config_missing' }
  | {
      state: 'runtime_config_present'
      source_revision: string
      assignment: KeeperRuntimeAssignmentState
    }
