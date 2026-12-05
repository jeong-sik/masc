import type { KeeperCostCoverage } from '../lib/keeper-cost-coverage'
import type { KeeperPortraitReading } from '../lib/keeper-portrait'
import type { KeeperTurnPulseReading } from '../lib/keeper-turn-pulse'
import type { KeeperActivationMode } from '../lib/keeper-activation-mode'
import type { KeeperApprovalQueueState } from './gate'
// MASC Dashboard — Core entity types (Agent, Task, Message, Board, Keeper)

// --- Core entities ---

export interface Agent {
  name: string
  agent_type?: string
  keeper_name?: string | null
  keeper_id?: string | null
  status?: 'active' | 'busy' | 'listening' | 'idle' | 'inactive' | 'offline'
  current_task: string | null
  context_ratio?: number
  session_bound_at?: string
  last_seen?: string
  capabilities?: string[]
  emoji?: string
  koreanName?: string
  model?: string
  synthetic?: boolean
}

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

// SSOT for mention-delivery status values. Consumers that decode this field
// from the wire (api/dashboard-workspace.ts, store-normalizers.ts) derive
// their guard from this array instead of repeating the literal set.
export const MENTION_DELIVERY_STATUSES = ['passive', 'pending', 'accepted', 'rejected'] as const
export type MentionDeliveryStatus = (typeof MENTION_DELIVERY_STATUSES)[number]

export interface Message {
  id?: string
  requestId?: string
  seq?: number
  from?: string
  content: string
  timestamp?: string
  type?: string
  workspace?: string
  mentionDelivery?: MentionDeliveryStatus
  mentions?: string[]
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

/** Persisted Board write-boundary audience; never inferred from rendered prose. */
export type BoardAudience =
  | { kind: 'targets'; targets: string[] }
  | { kind: 'broadcast' | 'thread_participants' | 'discoverable' }
  | { kind: 'unavailable'; reason: 'not_recorded' | 'invalid_payload' }

/** Current canonical addresses from the same effective configuration as routing. */
export type KeeperBoardAddress =
  | { state: 'ready'; target_ids: string[] }
  | { state: 'unavailable'; reason:
      | 'metadata_absent' | 'effective_metadata_unread'
      | 'not_reported' | 'invalid_payload' }
// --- Keeper Metrics ---

export interface InferenceTelemetry {
  system_fingerprint: string | null
  timings: {
    prompt_n: number | null
    prompt_ms: number | null
    prompt_per_second: number | null
    predicted_n: number | null
    predicted_ms: number | null
    predicted_per_second: number | null
    cache_n: number | null
  } | null
  reasoning_tokens: number | null
  peak_memory_gb: number | null
  request_latency_ms: number | null
  ttfrc_ms: number | null
  prefill_ms: number | null
}

export interface PromptSegmentTelemetry {
  bytes: number
  fingerprint: string | null
}

export interface PromptTelemetry {
  fingerprint: string | null
  total_bytes: number | null
  cacheable_bytes: number | null
  segments: Record<string, PromptSegmentTelemetry>
}

// Byte attribution of one turn's model input. `not_measured` carries no byte
// count: reading an absent measurement as 0 is what made 40% of Keeper turns
// look free (masc#32995). Splitting the union puts `attributed_bytes` only on
// the branch that has one, so `?? 0` on the other branch is a type error.
export type CtxAttribution =
  | {
      status: 'attributed'
      // The lane attempt that produced this attribution. It can differ from
      // the turn's settled runtime after a failover.
      runtime_profile: string
      attributed_bytes: number
      segments: Record<string, PromptSegmentTelemetry>
    }
  | { status: 'not_measured'; reason: string; detail: string | null }

export interface CtxCompositionTelemetry {
  actual_input_tokens: number | null
  attribution: CtxAttribution
}

export interface KeeperMetricPoint {
  ts: number
  context_ratio: number | null
  context_tokens: number | null
  context_max: number | null
  latency_ms: number | null
  channel: string
  cost_usd: number
  prompt_fingerprint: string | null
  prompt_metrics: PromptTelemetry | null
  ctx_composition: CtxCompositionTelemetry | null
  input_tokens: number | null
  output_tokens: number | null
  total_tokens: number | null
  wall_tokens_per_second: number | null
  inference_telemetry: InferenceTelemetry | null
  runtime_id?: string | null
  runtime_outcome?: string | null
  runtime_attempt_count?: number | null
}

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

export type KeeperLiveActivitySource =
  | 'keeper_meta'
  | 'tool_call'
  | 'approval_pending'

export interface KeeperLiveActivity {
  source?: KeeperLiveActivitySource | null
  at?: string | null
  age_s?: number | null
  tool?: string | null
  turn?: number | null
  keeper_turn_id?: number | null
}

export interface KeeperCurrentGate {
  kind?: 'approval_required' | string | null
  source?: string | null
  id?: string | null
  tool?: string | null
  turn_id?: number | null
  at?: string | null
  age_s?: number | null
  disposition?: string | null
  disposition_reason?: string | null
}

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
// order. trust-disposition.test.ts and test_keeper_trust_disposition
// each check this against api/fixtures/trust-dispositions.json.
export const TRUST_DISPOSITIONS = ['Pass', 'Alert', 'Blocked', 'Degraded'] as const

export type TrustDisposition = (typeof TRUST_DISPOSITIONS)[number]

export interface KeeperTrustSummary {
  disposition?: TrustDisposition | null
  disposition_reason?: string | null
  operator_disposition?: string | null
  operator_disposition_reason?: string | null
  needs_attention?: boolean | null
  attention_reason?: string | null
  next_human_action?: string | null
  latest_terminal_reason?: KeeperTrustTerminalReason | null
  latest_next_action?: string | null
  approval_state?: KeeperTrustApprovalState | null
  execution_summary?: KeeperTrustExecutionSummary | null
  latest_causal_event?: KeeperTrustLatestEvent | null
}

// Dashboard rendering union returned by `deriveLifecycleState`
// (keeper-store-normalize.ts). This is a display union, not the backend
// keeper FSM. Offline-detail rendering may surface terminal sub-states
// from `keeperDisplayStatus`; keep the accepted set explicit instead
// of trusting arbitrary wire strings.
export type KeeperLifecycleState =
  | 'active'
  | 'idle'
  | 'offline'
  | 'unbooted'
  | 'stopped'
  // Offline-detail sub-states emitted by keeperDisplayStatus.
  | 'paused'
  | 'crashed'
  | 'unknown'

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

// Aggregated metrics computed by the backend over a sliding window.
// Fields mirror dashboard_http_keeper_detail.ml summary output.
interface MetricsWindowTopItem {
  tool?: string
  kind?: string
  model?: string
  reason?: string
  trigger?: string
  count?: number
  [key: string]: unknown
}

export interface MetricsWindow {
  // -- Sample metadata --
  sample_points?: number
  window_sample_points?: number
  turn_points?: number
  window_turn_points?: number
  heartbeat_points?: number
  window_heartbeat_points?: number
  proactive_points?: number
  window_proactive_points?: number
  window_interactions?: number
  window_turns?: number
  window_series_max_lines?: number

  // -- Intervention --
  intervention_share?: number
  intervention_per_turn?: number

  // -- Tool --
  tool_call_count?: number

  // -- Top-N lists --
  top_work_kinds?: MetricsWindowTopItem[]
  top_tools?: MetricsWindowTopItem[]

  // Catch-all for future fields
  [key: string]: unknown
}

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
 *  {@link SANDBOX_PROFILE_COVERAGE}, which is the single driver of
 *  {@link toSandboxProfile} and {@link SANDBOX_PROFILE_OPTIONS}. Omitting it
 *  fails to typecheck. The OCaml half cannot be checked from here; the file
 *  named above is the only link, and adding a variant there means editing this
 *  union by hand. */
export type SandboxProfile = 'docker' | 'microvm' | 'remote_ssh'

/** Every {@link SandboxProfile} member, once, in the order the operator sees
 *  them in a select. `satisfies Record<SandboxProfile, true>` rejects both
 *  directions of drift: a missing key is an unsatisfied constraint, an extra
 *  key is an excess property. */
export const SANDBOX_PROFILE_COVERAGE = {
  docker: true,
  microvm: true,
  remote_ssh: true,
} as const satisfies Record<SandboxProfile, true>

/** The profile list in declaration order, derived from
 *  {@link SANDBOX_PROFILE_COVERAGE} so a new member reaches every select
 *  without a second edit. The assertion holds because the coverage record's
 *  keys are constrained to `SandboxProfile` above. */
export const SANDBOX_PROFILE_OPTIONS: readonly SandboxProfile[] = Object.keys(
  SANDBOX_PROFILE_COVERAGE,
) as SandboxProfile[]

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

/** Placeholder written into `KeeperConfig.sandbox_profile` when the response
 *  has no such key. The server omits it whenever the keeper's profile fails to
 *  load: `keeper_config_json` still answers `200` and the body then carries
 *  `config_error` with no sandbox keys
 *  (`lib/dashboard/dashboard_http_keeper_snapshot.mli`). A reader telling the
 *  operator what the server sent has to compare against this first, or it
 *  attributes the client's own placeholder to the server. */
export const UNKNOWN_SANDBOX_PROFILE = '(unknown sandbox_profile)'

/** The same substitution for `network_mode`, omitted on the same branch. */
export const UNKNOWN_NETWORK_MODE = '(unknown network_mode)'

/** Whether the profile runs the keeper inside a guest this host creates and
 *  discards, rather than on an account that outlives the turn. Three panel
 *  branches ask this question: `network_mode` accepts `none` only for a guest,
 *  the hardening guide card applies only to a guest, and switching profile
 *  rewrites a stored `none` back to `inherit` when the new profile has no
 *  guest to isolate.
 *
 *  `satisfies Record<SandboxProfile, boolean>` makes a new union member fail to
 *  typecheck until this record answers for it, so the question is never
 *  answered by a fallthrough. */
export const SANDBOX_PROFILE_IS_GUEST = {
  docker: true,
  microvm: true,
  remote_ssh: false,
} as const satisfies Record<SandboxProfile, boolean>

/** [SANDBOX_PROFILE_IS_GUEST] for a server-supplied string. An unreadable
 *  profile returns `false`: it is not known to run a guest, and the branches
 *  that read this widen what the operator may save. */
export function isGuestSandboxProfile(raw: string | null | undefined): boolean {
  const profile = toSandboxProfile(raw)
  return profile !== null && SANDBOX_PROFILE_IS_GUEST[profile]
}

/** The CLI that lists and follows a profile's containers. `remote_ssh` maps to
 *  `null` because it has none — `keeper_sandbox_control.ml` returns no
 *  containers for it (`Remote_ssh -> ([], None)`) and emits
 *  `managed_container_kind: null`. `null` means there is no command to print,
 *  not a command to guess.
 *
 *  `satisfies Record<SandboxProfile, string | null>` makes a new union member
 *  fail to typecheck until this record answers for it. */
export const SANDBOX_PROFILE_CONTAINER_CLI = {
  docker: 'docker',
  microvm: 'container',
  remote_ssh: null,
} as const satisfies Record<SandboxProfile, string | null>

/** [SANDBOX_PROFILE_CONTAINER_CLI] for a server-supplied string. Returns
 *  `null` for an unreadable profile as well as for one with no CLI. */
export function sandboxContainerCli(raw: string | null | undefined): string | null {
  const profile = toSandboxProfile(raw)
  return profile === null ? null : SANDBOX_PROFILE_CONTAINER_CLI[profile]
}

export interface Keeper {
  cost_coverage?: KeeperCostCoverage | null
  board_address?: KeeperBoardAddress
  /** Required by the live wire; absent local fixtures are explicitly unavailable. */
  portrait?: KeeperPortraitReading
  candle_balance_milli?: string | null
  candle_account_revision?: string | null
  declaration_only?: boolean
  preparation_requirements?: Array<'runtime_check_required' | 'sandbox_check_required' | 'declaration_invalid'>
  name: string
  keeper_id?: string | null
  pipeline_stage?: PipelineStage
  pipeline_stage_detail?: string | null
  lifecycle_phase?: KeeperPhase | null
  phase?: KeeperPhase | null
  runtime_class?: 'keeper'
  paused?: boolean
  /** Autoboot exclusion reason mirrored from `Keeper_runtime`.
   *  null when bootable. Surfaced from execution `keepers`. */
  exclusion_reason?: KeeperAutobootExclusionReason | null
  registered?: boolean
  emoji?: string
  koreanName?: string
  trace_id?: string
  model?: string
  primary_model?: string
  active_model?: string
  active_model_label?: string | null
  last_model_used?: string
  next_model_hint?: string | null
  runtime_id?: string | null
  runtime_canonical?: string | null
  selected_runtime_canonical?: string | null
  status: string
  keepalive_running?: boolean
  keeper_keepalive_interval_s?: number | null
  diagnostic?: KeeperDiagnostic | null
  registry_state?: string | null
  activation_mode?: KeeperActivationMode
  pause_state?: KeeperPauseState | null
  runtime_blocker_state?: KeeperRuntimeBlockerState | null
  runtime_blocker_class?: KeeperRuntimeBlockerClass | null
  runtime_blocker_summary?: string | null
  stop_cause?: StopCause | null
  needs_attention?: boolean | null
  attention_reason?: string | null
  next_human_action?: string | null
  config_error?: KeeperProfileConfigError | null
  // Normalized at the store boundary by `normalizeKeeperSandboxProfile`, so
  // this is already the runtime's closed set — null means the row carried no
  // readable profile, not that some profile is missing from the union.
  sandbox_profile?: SandboxProfile | null
  sandbox_target?: string | null
  keeper_last_error?: string | null
  blocked_task_count?: number | null
  goal_progress?: {
    linked_task_count?: number
    done_task_count?: number
    open_task_count?: number
    blocked_task_count?: number
    convergence?: number | null
  } | null
  created_at?: string
  updated_at?: string
  keeper_age_s?: number
  last_turn_ago_s?: number
  /** Turns per half-hour slot by outcome and cause; the server's turn pulse. */
  recent_turns?: KeeperTurnPulseReading
  last_proactive_ago_s?: number
  last_proactive_reason?: string | null
  last_proactive_preview?: string | null
  drift_count_total?: number
  trust?: KeeperTrustSummary | null
  turn_count?: number
  total_turns?: number
  total_tokens?: number
  last_latency_ms?: number
  last_activity_ago_s?: number
  last_activity_at?: string | null
  last_activity_source?: KeeperLiveActivitySource | null
  live_activity?: KeeperLiveActivity | null
  current_gate?: KeeperCurrentGate | null
  approval_queue_state?: KeeperApprovalQueueState | null
  context_ratio?: number | null
  context_tokens?: number | null
  context_max?: number | null
  context_source?: string | null
  context_metrics_unavailable?: KeeperContextMetricsUnavailable | null
  last_turn_usage?: KeeperLastTurnUsage | null
  context?: {
    source?: string | null
    context_ratio?: number | null
    context_tokens?: number | null
    context_max?: number | null
    // Provenance of a turn_record-sourced measurement: which
    // completed turn produced the numbers and its serialized request size.
    observed_at?: string | null
    turn_ref?: string | null
    absolute_turn?: number | null
    request_body_bytes?: number | null
    message_count?: number
    has_checkpoint?: boolean
  }
  recent_input_preview?: string | null
  recent_output_preview?: string | null
  recent_tool_names?: string[]
  // Observed audit fallback from the shell summary; not authored tool policy.
  latest_tool_names?: string[]
  latest_tool_call_count?: number | null
  tool_audit_source?: string | null
  tool_audit_at?: string | null
  conversation_tail_count?: number
  addressed_message_count?: number
  metrics_window?: MetricsWindow
  // Metrics time-series (from backend metrics_series)
  metrics_series?: KeeperMetricPoint[]
  inventory?: string[]
  relationships?: Record<string, string>
  supervisor_diagnostics?: KeeperSupervisorDiagnostics
  conditions?: KeeperConditions
}

/** Observable conditions that drive the keeper FSM.
 *  Serialized by [Keeper_state_machine.conditions_to_json]. */
export interface KeeperConditions {
  launch_pending: boolean
  fiber_alive: boolean
  operator_paused: boolean
  stop_requested: boolean
  drain_complete: boolean
}

export interface KeeperSupervisorCrashLogEntry {
  ts?: number
  reason?: string
}

interface KeeperSupervisorDiagnostics {
  restart_count?: number
  crash_log?: KeeperSupervisorCrashLogEntry[]
  last_failure_reason?: string | null
}

// --- Keeper Config (structured read-only view) ---

// The system prompt a keeper turn would send (#38354). A turn that cannot
// build it is refused, so the server sends the typed reason instead of text.
// A shape this client does not know fails only this field.
// A constitution ledger line the prompt left out. Every append ends with a
// newline, so only the file's last line can be unterminated.
export interface KeeperConstitutionRejectedLine {
  line: number
  line_end: 'newline_terminated' | 'unterminated_final_line'
  detail: string
}

// A constitution ledger line that decoded but was written under a name the
// keeper roster does not hold (its author, remover or replacer), so the
// prompt leaves out the article ids it touches.
export interface KeeperConstitutionIsolatedLine {
  line: number
  subject: string
  article_ids: string[]
}

export type KeeperConstitutionLedgerPreview =
  | { state: 'read'; rejected_lines: KeeperConstitutionRejectedLine[]; isolated_lines: KeeperConstitutionIsolatedLine[] }
  | { state: 'unreadable'; path: string; detail: string }

export type KeeperSystemPromptPreview =
  | { state: 'available'; effective: string; assembled: string; constitution_ledger: KeeperConstitutionLedgerPreview }
  | { state: 'unavailable'; reason: 'constitution_unreadable'; path: string; detail: string }
  | { state: 'unavailable'; reason: 'workspace_unavailable'; detail: string }
  | { state: 'unavailable'; reason: 'prompt_unrenderable'; detail: string }
  | { state: 'decode_failed'; detail: string }

interface KeeperConfigPrompt {
  instructions: string
  // The server emits exactly one shared block. keeper.constitution,
  // keeper.world and keeper.capabilities were folded into keeper by
  // #26823; decoding them produced three empty blocks and the panel rendered
  // nothing for the shared prompt.
  system_prompt_blocks: {
    system: {
      key: string
      source: string
      text: string
    }
  }
  system_prompt: KeeperSystemPromptPreview
  unified_user_message_preview: string
}

interface KeeperConfigExecution {
  models: string[]
  active_model: string
  active_model_label?: string | null
  verify: boolean
  selected_runtime_id: string
  selected_runtime_canonical: string
  runtime_options: string[]
  /** Declared `[runtime.lanes.<id>]` lane ids. An assignment may name one
   *  instead of a runtime; the server resolves lanes first. */
  lane_options: string[]
}


export interface KeeperConfigSkills {
  /** null inherits every published Skill; [] explicitly selects none. */
  names: string[] | null
}

export type KeeperManifestRevision =
  | { state: 'missing' }
  | { state: 'sha256'; value: string }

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

export interface KeeperConfigRevision {
  manifest: KeeperManifestRevision
  runtime_assignment: KeeperRuntimeAssignmentRevision
}

/** The server's answer when it could not read the revision at all —
 * dashboard_http_keeper_snapshot emits `{state:"unavailable", detail}` in
 * place of the manifest/runtime_assignment pair. Carried as its own arm so
 * the panel can show `detail` and a save cannot post it as a CAS expected
 * value. */
export interface KeeperConfigRevisionUnavailable {
  state: 'unavailable'
  detail: string
}

export type KeeperConfigRevisionState =
  | KeeperConfigRevision
  | KeeperConfigRevisionUnavailable

export interface KeeperConfigRuntimeTrust {
  disposition?: string | null
  disposition_reason?: string | null
  needs_attention?: boolean | null
  attention_reason?: string | null
  next_human_action?: string | null
  approval?: unknown
  execution?: unknown
  latest_causal_event?: unknown
}

interface KeeperConfigRuntime {
  paused: boolean
  registered: boolean
  keepalive_running: boolean
  registry_state?: string | null
  fiber_health: string
  runtime_blocker_class?: KeeperRuntimeBlockerClass | null
  active_model_label?: string | null
  runtime_blocker_summary?: string | null
}

interface KeeperConfigWorkspace {
  mention_targets: string[]
  board_interests: string[]
  bound_workspace_ids: string[]
}

export interface KeeperConfigOverrideFieldSource {
  field: string
  source: string | null
  live_source: string | null
  default_source: string | null
  default_source_kind: 'toml' | null
  default_manifest_path: string | null
  default_manifest_exists: boolean | null
  default_missing: boolean | null
  default_value: unknown
  live_value: unknown
}

interface KeeperConfigSources {
  live_meta_path: string
  default_manifest_path: string | null
  default_source_kind: 'toml' | null
  precedence: string[]
  has_live_override: boolean
  override_fields: string[]
  override_field_sources: KeeperConfigOverrideFieldSource[]
}

interface KeeperConfigMetrics {
  total_turns: number
  total_input_tokens: number
  total_output_tokens: number
  total_tokens: number
  total_cost_usd: KeeperCostCoverage | null
  last_model_used: string
  last_input_tokens: number
  last_output_tokens: number
  last_total_tokens: number
  last_latency_ms: number | null
  last_total_tokens_per_sec: number | null
  last_output_tokens_per_sec: number | null
}

export interface KeeperConfigFieldPresence {
  schema: string
  producer: string
  present_paths: string[]
}

export interface KeeperManifestWarning {
  code: string
  detail: string
}

export interface KeeperConfigWriteReceipt {
  revision: KeeperConfigRevision
  applied: boolean
  warnings: KeeperManifestWarning[]
}

export interface KeeperHookSlot {
  active: boolean
  source: string
  gates?: string[]
  effects?: string[]
  features?: string[]
}

interface KeeperHookIntrospection {
  scope: string | null
  slots: Record<string, KeeperHookSlot>
}

/** What a successful config POST did to the running lane. Absent on GET. */
export type KeeperConfigRuntimeSync = 'lane_restarted' | 'deferred_until_turn_end'

export type RemoteSshProbe =
  | { state: 'not_asked' }
  | { state: 'answered'; protocol_major: number; shim_release: string | null; observed_at_unix: number }
  | { state: 'failed'; at_unix: number; detail: string }

export interface RemoteSshEndpoint {
  name: string
  host: string
  user: string
  port: number
  remote_root: string
  observation: {
    probe: RemoteSshProbe
    last_dispatch:
      | null
      | { outcome: 'payload_finished'; at_unix: number; status: string }
      | { outcome: 'lane_failed'; at_unix: number; failure: string; detail: string }
    operator_action: string | null
  }
}

export type RemoteSshEndpointCatalog =
  | { state: 'available'; endpoints: RemoteSshEndpoint[] }
  | { state: 'unavailable'; detail: string }

export interface KeeperConfig {
  name: string
  config_revision: KeeperConfigRevisionState
  config_write?: KeeperConfigWriteReceipt
  runtime_sync?: KeeperConfigRuntimeSync
  config_transaction_warnings?: KeeperManifestWarning[]
  activation_mode: KeeperActivationMode
  group?: string | null
  max_context_override: number | null
  // The server's string, unnormalized. It is not a `SandboxProfile`: when the
  // response omits the field, a normalizer may write `UNKNOWN_SANDBOX_PROFILE`
  // here, and a future runtime member arrives before this bundle knows it. Anything
  // telling the operator what the server sent has to compare against that
  // constant first. `'docker' | 'microvm' | 'remote_ssh' | string`
  // collapsed to `string` anyway, so the literals only looked like a contract.
  // The contract is `toSandboxProfile`, which every reader goes through.
  sandbox_profile?: string
  network_mode?: 'none' | 'inherit' | string
  remote_endpoint?: string | null
  remote_ssh_endpoints?: RemoteSshEndpointCatalog
  voice_always_allow?: boolean | null
  keeper_last_error?: string | null
  sandbox_roots: string[]
  prompt: KeeperConfigPrompt
  execution: KeeperConfigExecution
  skills: KeeperConfigSkills
  hooks?: KeeperHookIntrospection
  runtime: KeeperConfigRuntime
  runtime_trust?: KeeperConfigRuntimeTrust | null
  workspace: KeeperConfigWorkspace
  sources: KeeperConfigSources
  metrics: KeeperConfigMetrics
  field_presence?: KeeperConfigFieldPresence
}
