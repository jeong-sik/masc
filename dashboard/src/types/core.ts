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
       ({ state: 'proven'; confirmation?: { operatorId: string; confirmedAt: string } } | { state: 'refuted'; reason: string | null }))

export type GoalConfirmationTiming =
  | { stage: 'awaiting_operator'; creationToProofSeconds: number | null; provenAt: string | null }
  | { stage: 'confirmed'; creationToProofSeconds: number | null; proofToConfirmationSeconds: number | null }

export type GoalProof =
  | { state: 'current'; completion: GoalProofCompletion; timing?: GoalConfirmationTiming }
  | { state: 'stale'; historical: Exclude<GoalProofCompletion, { state: 'idle' }> }
  | { state: 'unreadable'; detail: string }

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
