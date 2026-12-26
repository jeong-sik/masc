import { graphql } from 'relay-runtime'
import { exactFields, fail, number, parseUsage, type ExactLaneUsage } from './exact-lane-wire'
export type { ExactLaneUsage } from './exact-lane-wire'
import { isRecord } from '../lib/type-guards'
import { fetchRelayQuery } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type {
  DashboardExactLaneRunsPageQuery,
  DashboardExactLaneRunsPageQuery$data,
  LaneRunKind as GqlLaneRunKind,
} from '../__generated__/DashboardExactLaneRunsPageQuery.graphql'
import type {
  DashboardExactLaneRunDetailQuery,
  DashboardExactLaneRunDetailQuery$data,
} from '../__generated__/DashboardExactLaneRunDetailQuery.graphql'
import { parseSlotObservations, type SlotObservationState } from './exact-slot-observations'

export const dashboardExactLaneRunsPageQuery = graphql`
  query DashboardExactLaneRunsPageQuery(
    $limit: Int
    $laneId: String
    $runKind: LaneRunKind
    $status: LaneRunStatusFilter
    $cursor: String
  ) {
    laneRunsPage(
      limit: $limit
      laneId: $laneId
      runKind: $runKind
      status: $status
      cursor: $cursor
    ) {
      generatedAt
      count
      total
      hasMore
      nextCursor
      runs {
        runId
        runKind
        lane
        subjectId
        status
        failure {
          code
          detail
        }
        startedAt
        actor
        cursor
        elapsedSeconds
        selectedSlot
        completionOrigin
        usage {
          inputTokens
          outputTokens
          cacheCreationInputTokens
          cacheReadInputTokens
          costUsd
        }
        persistenceFailure {
          intendedStatus
          intendedFailure {
            code
            detail
          }
          error
          state
        }
        slotObservations {
          state
          detail
          observationsJson
        }
      }
    }
  }
`

export const dashboardExactLaneRunDetailQuery = graphql`
  query DashboardExactLaneRunDetailQuery($runId: String!) {
    laneRun(runId: $runId) {
      __typename
      ... on LaneRunDetailFound {
        generatedAt
        run {
          runId
          runKind
          lane
          subjectId
          status
          failure {
            code
            detail
          }
          startedAt
          actor
          cursor
          elapsedSeconds
          selectedSlot
          completionOrigin
          usage {
            inputTokens
            outputTokens
            cacheCreationInputTokens
            cacheReadInputTokens
            costUsd
          }
          persistenceFailure {
            intendedStatus
            intendedFailure {
              code
              detail
            }
            error
            state
          }
          slotObservations {
            state
            detail
            observationsJson
          }
        }
        inputJson
        outputJson
        inputAvailability {
          state
          error {
            code
            message
          }
        }
        outputAvailability {
          state
          error {
            code
            message
          }
        }
        skillEvidenceState
      }
      ... on LaneRunDetailNotFound {
        runId
      }
      ... on LaneRunDetailAmbiguous {
        runId
        reason
      }
    }
  }
`

export type ExactLaneRunStatus =
  | 'running'
  | 'succeeded'
  | 'cancelled'
  | 'failed'
  | 'completion_persistence_failed'
  | 'completion_durability_unknown'

export type ExactLaneIntendedStatus = 'succeeded' | 'cancelled' | 'failed'
export type ExactLanePersistenceState = 'not_persisted' | 'durability_unknown'

export type ExactLaneRunInput = { kind: 'exact'; payload: unknown }
export type ExactLanePayloadError = {
  code: 'source_unavailable' | 'missing_registration' | 'missing_completion' | 'invalid_payload' | 'snapshot_changed'
  message: string
}
export type ExactLanePayloadAvailability =
  | { state: 'available' }
  | { state: 'not_loaded' }
  | { state: 'unavailable'; error: ExactLanePayloadError }

export type ExactLaneAnswerSource =
  | { kind: 'exact_attempt'; slotId: string }
  | { kind: 'cli_lane_slot'; slotId: string }
  | { kind: 'vendor_system_one'; model: string; endpoint: string }

// A listing row. The exact input and output payloads are deliberately absent:
// a lane run embeds the whole rendered prompt, so carrying them here made one
// listing 246 MB. They arrive from the single-run detail endpoint when a row is opened.
export type ExactLaneCompletionOrigin = 'producer' | 'restart_replay'

export interface ExactLaneRunSummary {
  runId: string
  runKind: 'exact_output'
  /** The id the server gives (`Lane_run_identity.to_id`); a lane this build has no words for is shown by it. */
  lane: string
  subjectId: string | null
  actor: string
  startedAt: number
  status: ExactLaneRunStatus
  elapsedSeconds?: number
  completionOrigin?: ExactLaneCompletionOrigin
  usage?: ExactLaneUsage | null
  code?: string
  detail?: string
  intendedStatus?: ExactLaneIntendedStatus
  intendedCode?: string
  intendedDetail?: string
  persistenceError?: string
  persistenceState?: ExactLanePersistenceState
  // Opaque configured exact-lane slot. This is not separately authoritative
  // provider/model attribution. Running rows have no terminal value yet.
  selectedSlot?: string | null
  slotObservations?: SlotObservationState
}

// The payload half of an opened run. Exact and Verifier runs share it.
export interface LaneRunPayloads {
  input: ExactLaneRunInput
  output?: unknown
  payloadAvailability: {
    input: ExactLanePayloadAvailability
    output: ExactLanePayloadAvailability | null
  }
  skillEvidence: { state: 'no_keeper_skills' }
}

// One opened run, payloads included.
export interface ExactLaneRunRecord extends ExactLaneRunSummary, LaneRunPayloads {
  // Board attention may be answered before an exact-lane slot runs. Keep the
  // answer source separate from selectedSlot, which only names an accepted
  // exact-flow or CLI slot.
  answerSource?: ExactLaneAnswerSource
}

// A Verifier review retained in the Task or Goal registry. The listing
// without a run_kind filter returns these beside exact-output rows. They carry
// no usage, completion origin or persistence fields: those belong to the
// exact-output registry only. `subjectId` is the Task or Goal id.
interface VerifierLaneRunFields {
  runId: string
  lane: 'verifier_exact'
  subjectId: string
  actor: string
  startedAt: number
  // Both are absent while running; a completed review always reports them.
  elapsedSeconds?: number
  selectedSlot?: string | null
}

// The statuses the Task verifier's standalone lane reports for a run.
export type TaskVerificationRunStatus =
  | 'running'
  | 'approved'
  | 'rejected'
  | 'infrastructure_unavailable'
  | 'not_reviewed'
  | 'execution_pending'
  | 'execution_repair_required'
  | 'commit_failed'
  | 'raised'
  | 'review_cancelled'
  | 'superseded_by'

export interface TaskVerificationLaneRunSummary extends VerifierLaneRunFields {
  runKind: 'task_verification'
  status: TaskVerificationRunStatus
}

// The statuses the Goal verifier's standalone lane reports for a run.
export type GoalVerificationRunStatus =
  | 'running'
  | 'reviewed'
  | 'committed'
  | 'deferred'
  | 'raised'
  | 'superseded'
  | 'review_cancelled'

export interface GoalVerificationLaneRunSummary extends VerifierLaneRunFields {
  runKind: 'goal_verification'
  status: GoalVerificationRunStatus
}

export type VerifierLaneRunSummary = TaskVerificationLaneRunSummary | GoalVerificationLaneRunSummary
export type LaneRunSummary = ExactLaneRunSummary | VerifierLaneRunSummary
export type LaneRunKind = LaneRunSummary['runKind']
export type LaneRunRecord =
  | ExactLaneRunRecord
  | (TaskVerificationLaneRunSummary & LaneRunPayloads)
  | (GoalVerificationLaneRunSummary & LaneRunPayloads)

export interface LaneRunsResponse<Run extends LaneRunSummary = LaneRunSummary> {
  runs: Run[]
  count: number
  total: number
  hasMore: boolean
  nextCursor?: string | null
  generatedAt: string
}

// Records keyed by every label, so a label added to the type without a row
// here fails to compile. Mirrors Verification_run_registry.outcome_label and
// Goal_verification_run_registry.outcome_label plus "running".
const TASK_VERIFICATION_STATUSES: Record<TaskVerificationRunStatus, true> = {
  running: true,
  approved: true,
  rejected: true,
  infrastructure_unavailable: true,
  not_reviewed: true,
  execution_pending: true,
  execution_repair_required: true,
  commit_failed: true,
  raised: true,
  review_cancelled: true,
  superseded_by: true,
}
const GOAL_VERIFICATION_STATUSES: Record<GoalVerificationRunStatus, true> = {
  running: true,
  reviewed: true,
  committed: true,
  deferred: true,
  raised: true,
  superseded: true,
  review_cancelled: true,
}

function string(value: unknown, context: string): string {
  if (typeof value !== 'string' || value.trim() === '') fail(`${context} must be a non-empty string`)
  return value
}

function parseInput(raw: unknown, context: string): ExactLaneRunInput {
  if (!isRecord(raw)) fail(`${context} must be an object`)
  const kind = string(raw.kind, `${context}.kind`)
  if (kind === 'exact') {
    exactFields(raw, ['kind', 'payload'], [], context)
    return { kind, payload: raw.payload }
  }
  return fail(`${context}.kind has unknown value ${JSON.stringify(kind)}`)
}

function parseBoardAnswerSource(
  output: unknown,
  selectedSlot: string | null | undefined,
  context: string,
): ExactLaneAnswerSource {
  if (!isRecord(output)) fail(`${context} must be an object`)
  exactFields(output, ['verdict', 'slot_id', 'source', 'judged_at'], [], context)
  if (!isRecord(output.verdict)) fail(`${context}.verdict must be an object`)
  exactFields(output.verdict, ['decision', 'rationale'], [], `${context}.verdict`)
  const decision = string(output.verdict.decision, `${context}.verdict.decision`)
  if (decision !== 'relevant' && decision !== 'not_relevant') {
    fail(`${context}.verdict.decision has unknown value ${JSON.stringify(decision)}`)
  }
  string(output.verdict.rationale, `${context}.verdict.rationale`)
  const slotId = string(output.slot_id, `${context}.slot_id`)
  number(output.judged_at, `${context}.judged_at`)
  const source = output.source
  if (!isRecord(source)) fail(`${context}.source must be an object`)
  const sourceContext = `${context}.source`
  const kind = string(source.kind, `${sourceContext}.kind`)
  if (kind === 'exact_attempt') {
    exactFields(source, ['kind', 'call_id', 'plan_fingerprint', 'request_body_sha256'], [], sourceContext)
    string(source.call_id, `${sourceContext}.call_id`)
    string(source.plan_fingerprint, `${sourceContext}.plan_fingerprint`)
    string(source.request_body_sha256, `${sourceContext}.request_body_sha256`)
    if (selectedSlot !== slotId) fail(`${context}.slot_id must match selected_slot`)
    return { kind, slotId }
  }
  if (kind === 'cli_lane_slot') {
    exactFields(source, ['kind'], [], sourceContext)
    if (selectedSlot !== slotId) fail(`${context}.slot_id must match selected_slot`)
    return { kind, slotId }
  }
  if (kind === 'vendor_system_one') {
    exactFields(source, ['kind', 'endpoint', 'model', 'request_body_sha256'], [], sourceContext)
    const endpoint = string(source.endpoint, `${sourceContext}.endpoint`)
    const model = string(source.model, `${sourceContext}.model`)
    string(source.request_body_sha256, `${sourceContext}.request_body_sha256`)
    if (selectedSlot !== null) fail(`${context} vendor source must not have selected_slot`)
    if (slotId !== model) fail(`${context}.slot_id must match source.model`)
    return { kind, model, endpoint }
  }
  return fail(`${sourceContext}.kind has unknown value ${JSON.stringify(kind)}`)
}

function verifierStatus<Status extends string>(
  table: Record<Status, true>,
  value: unknown,
  context: string,
): Status {
  const status = string(value, context)
  if (!Object.hasOwn(table, status)) fail(`${context} has unknown value ${JSON.stringify(status)}`)
  return status as Status
}

export interface LaneRunsQuery {
  runKind?: LaneRunKind
  lane?: string
  /** The server knows `running` alone: the runs registered and not yet
   *  finished. */
  status?: 'running'
  limit?: number
  before?: ExactLaneRunCursor
}

// The cursor is the caller's own last row, not server state: the server keeps
// nothing between calls, and carrying the run_id alongside the timestamp is
// what stops two runs recorded in the same float second from straddling a page
// boundary.
export type ExactLaneRunCursor = { startedAt: number; runId: string; cursor?: string }

/** Encodes a `(startedAt, runId)` boundary into the exact Relay cursor accepted
 *  by `Query.laneRunsPage(cursor:)` (`Graphql_relay_connection.encode_key_cursor`). */
export function encodeLaneRunCursor(cursor: ExactLaneRunCursor): string {
  if (cursor.cursor !== undefined && cursor.cursor !== '') return cursor.cursor
  if (!Number.isFinite(cursor.startedAt)) fail('cursor.startedAt must be a finite number')
  const normalized = cursor.startedAt === 0 ? 0 : cursor.startedAt
  const buf = new ArrayBuffer(8)
  const view = new DataView(buf)
  view.setFloat64(0, normalized, false)
  const hi = view.getUint32(0, false).toString(16).padStart(8, '0')
  const lo = view.getUint32(4, false).toString(16).padStart(8, '0')
  const raw = `laneRun:${hi}${lo}:${cursor.runId}`
  const bytes = new TextEncoder().encode(raw)
  let binary = ''
  for (const byte of bytes) binary += String.fromCharCode(byte)
  return btoa(binary)
}

type GqlLaneRunNode = DashboardExactLaneRunsPageQuery$data['laneRunsPage']['runs'][number]
type GqlPayloadAvailability = NonNullable<
  Extract<DashboardExactLaneRunDetailQuery$data['laneRun'], { __typename: 'LaneRunDetailFound' }>['outputAvailability']
>

function toGqlRunKind(kind: LaneRunKind | undefined): GqlLaneRunKind | undefined {
  switch (kind) {
    case undefined:
      return undefined
    case 'exact_output':
      return 'EXACT_OUTPUT'
    case 'task_verification':
      return 'TASK_VERIFICATION'
    case 'goal_verification':
      return 'GOAL_VERIFICATION'
  }
}

function mapGqlRunKind(kind: string, context: string): LaneRunKind {
  switch (kind) {
    case 'EXACT_OUTPUT':
      return 'exact_output'
    case 'TASK_VERIFICATION':
      return 'task_verification'
    case 'GOAL_VERIFICATION':
      return 'goal_verification'
    default:
      return fail(`${context}.runKind has unknown value ${JSON.stringify(kind)}`)
  }
}

function mapGqlCompletionOrigin(origin: string | null | undefined, context: string): ExactLaneCompletionOrigin | undefined {
  if (origin == null) return undefined
  switch (origin) {
    case 'PRODUCER':
      return 'producer'
    case 'RESTART_REPLAY':
      return 'restart_replay'
    default:
      return fail(`${context}.completionOrigin has unknown value ${JSON.stringify(origin)}`)
  }
}

function mapGqlIntendedStatus(status: string, context: string): ExactLaneIntendedStatus {
  switch (status) {
    case 'SUCCEEDED':
      return 'succeeded'
    case 'CANCELLED':
      return 'cancelled'
    case 'FAILED':
      return 'failed'
    default:
      return fail(`${context}.intendedStatus has unknown value ${JSON.stringify(status)}`)
  }
}

function mapGqlPersistenceState(state: string, context: string): ExactLanePersistenceState {
  switch (state) {
    case 'NOT_PERSISTED':
      return 'not_persisted'
    case 'DURABILITY_UNKNOWN':
      return 'durability_unknown'
    default:
      return fail(`${context}.state has unknown value ${JSON.stringify(state)}`)
  }
}

function mapGqlExactStatus(status: string, context: string): ExactLaneRunStatus {
  switch (status) {
    case 'RUNNING':
      return 'running'
    case 'SUCCEEDED':
      return 'succeeded'
    case 'CANCELLED':
      return 'cancelled'
    case 'FAILED':
      return 'failed'
    case 'COMPLETION_PERSISTENCE_FAILED':
      return 'completion_persistence_failed'
    case 'COMPLETION_DURABILITY_UNKNOWN':
      return 'completion_durability_unknown'
    default:
      return fail(`${context}.status has unknown exact status ${JSON.stringify(status)}`)
  }
}

function mapGqlTaskVerificationStatus(status: string, context: string): TaskVerificationRunStatus {
  const lower = status.toLowerCase()
  return verifierStatus(TASK_VERIFICATION_STATUSES, lower, `${context}.status`)
}

function mapGqlGoalVerificationStatus(status: string, context: string): GoalVerificationRunStatus {
  const lower = status.toLowerCase()
  return verifierStatus(GOAL_VERIFICATION_STATUSES, lower, `${context}.status`)
}

function mapGqlSlotObservations(
  raw: GqlLaneRunNode['slotObservations'],
): SlotObservationState | undefined {
  if (raw == null) return undefined
  switch (raw.state) {
    case 'UNOBSERVED':
      return { state: 'unobserved' }
    case 'UNAVAILABLE':
      return { state: 'unavailable', detail: raw.detail ?? 'slot observations unavailable' }
    case 'AVAILABLE': {
      if (typeof raw.observationsJson !== 'string') {
        return { state: 'unavailable', detail: 'slot observations payload missing' }
      }
      try {
        const parsed: unknown = JSON.parse(raw.observationsJson)
        return parseSlotObservations({ state: 'available', observations: parsed })
      } catch {
        return { state: 'unavailable', detail: 'slot observations JSON invalid' }
      }
    }
    default:
      return { state: 'unavailable', detail: `unknown slot observation state: ${String(raw.state)}` }
  }
}

function mapGqlUsage(
  raw: GqlLaneRunNode['usage'],
  status: ExactLaneRunStatus,
  context: string,
): ExactLaneUsage | null | undefined {
  if (status === 'running') return undefined
  if (raw == null) return null
  return parseUsage(
    {
      input_tokens: raw.inputTokens,
      output_tokens: raw.outputTokens,
      cache_creation_input_tokens: raw.cacheCreationInputTokens,
      cache_read_input_tokens: raw.cacheReadInputTokens,
      cost_usd: raw.costUsd ?? undefined,
    },
    `${context}.usage`,
  )
}

function mapGqlRunSummary(raw: GqlLaneRunNode, context: string): LaneRunSummary {
  const runId = string(raw.runId, `${context}.runId`)
  const runKind = mapGqlRunKind(raw.runKind, context)
  const actor = string(raw.actor, `${context}.actor`)
  const startedAt = number(raw.startedAt, `${context}.startedAt`)

  if (runKind === 'exact_output') {
    const lane = string(raw.lane, `${context}.lane`)
    const status = mapGqlExactStatus(raw.status, context)
    const persistenceFailure =
      status === 'completion_persistence_failed' || status === 'completion_durability_unknown'
    const pf = raw.persistenceFailure
    if (persistenceFailure && pf == null) {
      fail(`${context}.persistenceFailure is required for ${status}`)
    }
    const intendedStatus = pf != null ? mapGqlIntendedStatus(pf.intendedStatus, `${context}.persistenceFailure`) : undefined
    const persistenceState = pf != null ? mapGqlPersistenceState(pf.state, `${context}.persistenceFailure`) : undefined
    const expectedPersistenceState =
      status === 'completion_persistence_failed'
        ? 'not_persisted'
        : status === 'completion_durability_unknown'
          ? 'durability_unknown'
          : undefined
    if (persistenceState !== expectedPersistenceState) {
      fail(`${context}.persistenceFailure.state must be ${JSON.stringify(expectedPersistenceState)}`)
    }
    const completionOrigin = status === 'running' ? undefined : mapGqlCompletionOrigin(raw.completionOrigin, context)
    if (status !== 'running' && completionOrigin === undefined) {
      fail(`${context}.completionOrigin is required for completed exact run`)
    }
    const selectedSlot =
      status === 'running'
        ? undefined
        : raw.selectedSlot == null
          ? null
          : string(raw.selectedSlot, `${context}.selectedSlot`)
    const elapsedSeconds =
      status === 'running' || raw.elapsedSeconds == null
        ? undefined
        : number(raw.elapsedSeconds, `${context}.elapsedSeconds`)
    const usage = mapGqlUsage(raw.usage, status, context)
    if (
      completionOrigin === 'restart_replay'
      && (status !== 'failed' || elapsedSeconds !== undefined || selectedSlot !== null || usage !== null)
    ) {
      fail(`${context} restart observation must be a failed row without measured duration, slot or usage`)
    }
    if (persistenceFailure && completionOrigin !== 'producer') {
      fail(`${context} pending completion must have producer origin`)
    }
    if (status === 'failed' && raw.failure == null) {
      fail(`${context}.failure is required when status is FAILED`)
    }
    if (intendedStatus === 'failed' && pf?.intendedFailure == null) {
      fail(`${context}.persistenceFailure.intendedFailure is required when intendedStatus is FAILED`)
    }
    return {
      runId,
      runKind: 'exact_output',
      lane,
      subjectId: raw.subjectId == null ? null : string(raw.subjectId, `${context}.subjectId`),
      actor,
      startedAt,
      status,
      elapsedSeconds,
      completionOrigin,
      usage,
      code: status === 'failed' ? string(raw.failure?.code, `${context}.failure.code`) : undefined,
      detail: status === 'failed' ? string(raw.failure?.detail, `${context}.failure.detail`) : undefined,
      intendedStatus,
      intendedCode:
        intendedStatus === 'failed'
          ? string(pf?.intendedFailure?.code, `${context}.persistenceFailure.intendedFailure.code`)
          : undefined,
      intendedDetail:
        intendedStatus === 'failed'
          ? string(pf?.intendedFailure?.detail, `${context}.persistenceFailure.intendedFailure.detail`)
          : undefined,
      persistenceError: persistenceFailure ? string(pf?.error, `${context}.persistenceFailure.error`) : undefined,
      persistenceState,
      selectedSlot,
      slotObservations: mapGqlSlotObservations(raw.slotObservations),
    }
  }

  if (raw.lane !== 'verifier_exact') fail(`${context}.lane must be verifier_exact`)
  const subjectId = string(raw.subjectId, `${context}.subjectId`)
  const status =
    runKind === 'task_verification'
      ? mapGqlTaskVerificationStatus(raw.status, context)
      : mapGqlGoalVerificationStatus(raw.status, context)
  const running = status === 'running'
  const selectedSlot = running
    ? undefined
    : raw.selectedSlot == null
      ? null
      : string(raw.selectedSlot, `${context}.selectedSlot`)
  const base: VerifierLaneRunFields = {
    runId,
    lane: 'verifier_exact',
    subjectId,
    actor,
    startedAt,
    elapsedSeconds: running ? undefined : number(raw.elapsedSeconds, `${context}.elapsedSeconds`),
    selectedSlot,
  }
  if (runKind === 'task_verification') {
    return { ...base, runKind: 'task_verification', status: status as TaskVerificationRunStatus }
  }
  return { ...base, runKind: 'goal_verification', status: status as GoalVerificationRunStatus }
}

function mapGqlPayloadAvailability(
  raw: GqlPayloadAvailability,
  context: string,
): ExactLanePayloadAvailability {
  switch (raw.state) {
    case 'AVAILABLE':
      return { state: 'available' }
    case 'NOT_LOADED':
      return { state: 'not_loaded' }
    case 'UNAVAILABLE': {
      if (raw.error == null) fail(`${context}.error is required when state is UNAVAILABLE`)
      const message = string(raw.error.message, `${context}.error.message`)
      switch (raw.error.code) {
        case 'SOURCE_UNAVAILABLE':
          return { state: 'unavailable', error: { code: 'source_unavailable', message } }
        case 'MISSING_REGISTRATION':
          return { state: 'unavailable', error: { code: 'missing_registration', message } }
        case 'MISSING_COMPLETION':
          return { state: 'unavailable', error: { code: 'missing_completion', message } }
        case 'INVALID_PAYLOAD':
          return { state: 'unavailable', error: { code: 'invalid_payload', message } }
        case 'SNAPSHOT_CHANGED':
          return { state: 'unavailable', error: { code: 'snapshot_changed', message } }
        default:
          return fail(`${context}.error.code has unknown value ${JSON.stringify(raw.error.code)}`)
      }
    }
    default:
      return fail(`${context}.state has unknown value ${JSON.stringify(raw.state)}`)
  }
}

function mapGqlLaneRunsPage(
  page: DashboardExactLaneRunsPageQuery$data['laneRunsPage'],
  query: LaneRunsQuery,
): Result<LaneRunsResponse, ApiError> {
  try {
    if (!Number.isSafeInteger(page.count) || page.count < 0) {
      fail('laneRunsPage.count must be a non-negative safe integer')
    }
    if (!Number.isSafeInteger(page.total) || page.total < 0) {
      fail('laneRunsPage.total must be a non-negative safe integer')
    }
    const runs = page.runs.map((run, index) => mapGqlRunSummary(run, `runs[${index}]`))
    if (page.count !== runs.length) fail('laneRunsPage.count must match runs.length')
    if (query.runKind === 'exact_output') {
      runs.forEach((run, index) => {
        if (run.runKind !== 'exact_output') {
          fail(`runs[${index}].run_kind must be exact_output on an exact_output page`)
        }
      })
    }
    if (query.status === 'running') {
      runs.forEach((run, index) => {
        if (run.status !== 'running') {
          fail(`runs[${index}].status must be running on a status=running page`)
        }
      })
    }
    return ok({
      runs,
      count: page.count,
      total: page.total,
      hasMore: page.hasMore,
      nextCursor: page.nextCursor ?? null,
      generatedAt: string(page.generatedAt, 'laneRunsPage.generatedAt'),
    })
  } catch (error) {
    return err({
      kind: 'decode',
      status: null,
      code: 'decode',
      message: error instanceof Error ? error.message : String(error),
      retryable: false,
    })
  }
}

function mapGqlLaneRunDetail(
  result: DashboardExactLaneRunDetailQuery$data['laneRun'],
): Result<LaneRunRecord, ApiError> {
  switch (result.__typename) {
    case 'LaneRunDetailNotFound':
      return err({
        kind: 'not_found',
        status: 404,
        code: 'lane_run_not_found',
        message: `Lane run not found: ${result.runId}`,
        retryable: false,
      })
    case 'LaneRunDetailAmbiguous':
      return err({
        kind: 'conflict_cas',
        status: 409,
        code: 'lane_run_ambiguous',
        message: result.reason,
        retryable: false,
      })
    case 'LaneRunDetailFound': {
      try {
        const summary = mapGqlRunSummary(result.run, 'laneRun.run')
        const inputAvailability = mapGqlPayloadAvailability(
          result.inputAvailability,
          'laneRun.inputAvailability',
        )
        const outputAvailability =
          result.outputAvailability == null
            ? null
            : mapGqlPayloadAvailability(result.outputAvailability, 'laneRun.outputAvailability')
        if ((summary.status === 'running') !== (outputAvailability === null)) {
          fail('laneRun.outputAvailability must be null exactly while running')
        }
        if (result.skillEvidenceState !== 'NO_KEEPER_SKILLS') {
          fail(`laneRun.skillEvidenceState has unknown value ${JSON.stringify(result.skillEvidenceState)}`)
        }
        let parsedInput: unknown
        try {
          parsedInput = JSON.parse(result.inputJson)
        } catch {
          fail('laneRun.inputJson must be valid JSON')
        }
        const input = parseInput(parsedInput, 'laneRun.input')
        let output: unknown
        if (outputAvailability?.state === 'available') {
          if (typeof result.outputJson !== 'string') {
            fail('laneRun.outputJson must be present when outputAvailability is AVAILABLE')
          }
          try {
            output = JSON.parse(result.outputJson)
          } catch {
            fail('laneRun.outputJson must be valid JSON')
          }
        }
        const payloads: LaneRunPayloads = {
          input,
          output,
          payloadAvailability: { input: inputAvailability, output: outputAvailability },
          skillEvidence: { state: 'no_keeper_skills' },
        }
        if (summary.runKind === 'exact_output') {
          const answerSource =
            summary.lane === 'board_attention_exact'
            && (summary.status === 'succeeded' || summary.intendedStatus === 'succeeded')
            && outputAvailability?.state === 'available'
              ? parseBoardAnswerSource(output, summary.selectedSlot, 'laneRun.output')
              : undefined
          return ok({ ...summary, ...payloads, answerSource })
        }
        if (summary.runKind === 'task_verification') {
          return ok({ ...summary, ...payloads })
        }
        return ok({ ...summary, ...payloads })
      } catch (error) {
        return err({
          kind: 'decode',
          status: null,
          code: 'decode',
          message: error instanceof Error ? error.message : String(error),
          retryable: false,
        })
      }
    }
    default:
      return err({
        kind: 'decode',
        status: null,
        code: 'decode',
        message: `Unknown LaneRunDetailResult variant: ${String(result.__typename)}`,
        retryable: false,
      })
  }
}

export async function fetchLaneRunsPageGql(
  query: LaneRunsQuery,
  signal?: AbortSignal,
): Promise<Result<LaneRunsResponse, ApiError>> {
  const res = await fetchRelayQuery<DashboardExactLaneRunsPageQuery>(
    dashboardExactLaneRunsPageQuery,
    {
      limit: query.limit,
      laneId: query.lane,
      runKind: toGqlRunKind(query.runKind),
      status: query.status === 'running' ? 'RUNNING' : undefined,
      cursor: query.before != null ? encodeLaneRunCursor(query.before) : undefined,
    },
    { signal },
  )
  if (!res.ok) return res
  return mapGqlLaneRunsPage(res.value.laneRunsPage, query)
}

export async function fetchLaneRunDetailGql(
  runId: string,
  signal?: AbortSignal,
): Promise<Result<LaneRunRecord, ApiError>> {
  const res = await fetchRelayQuery<DashboardExactLaneRunDetailQuery>(
    dashboardExactLaneRunDetailQuery,
    { runId },
    { signal },
  )
  if (!res.ok) return res
  return mapGqlLaneRunDetail(res.value.laneRun)
}
