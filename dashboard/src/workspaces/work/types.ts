import type { PortraitSlot } from '../../lib/keeper-portrait'
import { parseUniqueJson } from '../../lib/json-unique'
import { createSseParser } from '../../lib/sse-reader'
import { isRecord, isStringArray } from '../../lib/type-guards'
/**
 * Work Workspace (`2 Work`) — Shared Props, Closed-Sum Wire Types, Decoders & Safe Formatters.
 *
 * Constitution invariants enforced here:
 * - Strict closed-sum `GoalPhase` decoder rejects any Goal object carrying a legacy `status` field.
 * - Strict closed-sum `TaskStatus` with accurate mutually-consistent filter counts
 *   (`active = Claimed + InProgress`, eliminating contradictory active vs in_progress metrics).
 * - Goalless tasks may link to a Goal once; already-linked tasks are refused (`Already_assigned`).
 * - Candle `supply.*_milli` & `decayed_milli` arrive as decimal strings while `balance_milli` is numeric;
 *   all milli parsers distinguish absent (`"없음"`) from zero (`"0.000"`).
 */

import type { KeeperAskReturnsTo } from '../../__generated__/KeeperAsksOpenQuery.graphql'
import type { StoredHandoff } from '../../store-normalizers'
import type {
  ApprovalQueuePhase,
  GateDecisionSource,
  KeeperApprovalCableHandover,
  KeeperExactAttemptState,
  KeeperSummaryAttemptDisposition,
} from '../../types/gate'
import { goalPhaseSemanticTone } from '../../lib/goal-phase-tone'
import type { AwaitingGoal } from './inbox-goals'
import type { OutsideTextQuestion } from './outside-text-question'
import { formatMilliCandleObserved } from '../../api/keeper-diagnostics'
import type { GoalProof } from '../../types/core'
import { ok, err, type Result } from '../../lib/result'
import { decodeReviewObservation, type ReviewObservation } from '../../lib/review-observation'
import { fetchDashboardShellPaths } from '../../api/dashboard-shell-paths'
import { authSession, canAccessMemberWorkspace } from '../../core/auth'
import { type ApiError, apiMutateText } from '../../core/transport'
import { noticeNamesFor } from '../../core/observer-notice'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { asNonEmptyString, asString } from '../../lib/json-coerce'

export type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'

export { normalizeWorkSubroute, type WorkSubroute } from './subroutes'

/** The workspace a write means. The server refuses one that names another. */
export interface ExpectedWorkspace {
  readonly base_path: string
  readonly masc_root: string
}

// ── Safe Type Guards ──────────────────────────────────────────────────────

// ── Workspace Precondition & MCP Tool Helper (Core Transport Only) ────────

/** Reads which workspace this dashboard shows, from `Query.dashboardShell`. */
export async function readWorkspacePrecondition(
  signal?: AbortSignal,
): Promise<Result<ExpectedWorkspace, ApiError>> {
  if (!canAccessMemberWorkspace(authSession.peek())) {
    return err({
      kind: 'forbidden',
      status: null,
      code: 'member_only',
      message: '워크스페이스 구성원(Admin/Worker)만 작업 공간 경로를 조회할 수 있습니다.',
      retryable: false,
    })
  }
  const abortedResult = (): Result<ExpectedWorkspace, ApiError> =>
    err({
      kind: 'aborted',
      status: null,
      code: 'aborted',
      message: '작업 공간 경로 조회가 취소되었습니다.',
      retryable: true,
    })
  if (signal?.aborted) return abortedResult()

  // Decouple caller-scoped AbortSignal from the shared resourceCache flight so
  // one unmounting view cannot abort a shared fetch and leave the cache stuck.
  const sharedFetch = resourceCache.fetch<ExpectedWorkspace>(
    'work:workspace-precondition',
    async (s) => {
      const res = await fetchDashboardShellPaths(s)
      return res.ok
        ? ok({ base_path: res.value.effective_base_path, masc_root: res.value.effective_masc_root })
        : res
    },
    { ttlMs: 30_000, topics: ['workspace', 'config', ...noticeNamesFor(['shell'])] },
  )

  let obs: Awaited<typeof sharedFetch> | null = null
  if (signal) {
    let onAbort: (() => void) | null = null
    try {
      const aborted = new Promise<null>((resolve) => {
        onAbort = () => resolve(null)
        signal.addEventListener('abort', onAbort, { once: true })
      })
      obs = await Promise.race([sharedFetch, aborted])
    } finally {
      if (onAbort) signal.removeEventListener('abort', onAbort)
    }
    if (obs === null || signal.aborted) return abortedResult()
  } else {
    obs = await sharedFetch
  }
  if (obs.kind === 'value') return ok(obs.data)
  if (obs.kind === 'failed') return err(obs.error)
  return err({
    kind: 'server',
    status: null,
    code: 'workspace_unavailable',
    message: '작업 공간 경로를 확인할 수 없습니다.',
    retryable: true,
  })
}

const MCP_PROTOCOL_VERSION = '2026-07-28'
let mcpSeq = 1

export async function callMcpToolViaCore(
  toolName: string,
  args: Record<string, unknown>,
  signal?: AbortSignal,
): Promise<Result<{ rawText: string; parsed: unknown }, ApiError>> {
  if (!canAccessMemberWorkspace(authSession.peek())) {
    return err({
      kind: 'forbidden',
      status: null,
      code: 'member_only',
      message: '워크스페이스 MCP 도구 호출은 구성원(Admin/Worker) 세션 전용입니다.',
      retryable: false,
    })
  }
  const id = `work-${Date.now()}-${mcpSeq++}`
  const body = {
    jsonrpc: '2.0',
    id,
    method: 'tools/call',
    params: {
      name: toolName,
      arguments: args,
      _meta: {
        'io.modelcontextprotocol/protocolVersion': MCP_PROTOCOL_VERSION,
        'io.modelcontextprotocol/clientCapabilities': {},
      },
    },
  }
  const res = await apiMutateText('POST', '/mcp', body, {
    headers: {
      Accept: 'application/json, text/event-stream',
      'Mcp-Protocol-Version': MCP_PROTOCOL_VERSION,
      'Mcp-Method': 'tools/call',
      'Mcp-Name': toolName,
    },
    signal,
  })
  if (!res.ok) return res

  const { status, contentType, text } = res.value
  const media = contentType?.split(';', 1)[0]?.trim().toLowerCase()
  if (status !== 200 || (media !== 'application/json' && media !== 'text/event-stream')) {
    return err({ kind: 'decode', status, code: 'invalid_rpc_media', message: 'MCP 응답의 HTTP 상태나 Content-Type이 유효하지 않습니다.', retryable: false })
  }
  const replies: Record<string, unknown>[] = []
  function collect(payload: string) {
    let value: unknown
    try { value = parseUniqueJson(payload) } catch { return }
    if (!isRecord(value) || value.jsonrpc !== '2.0' || value.id !== id || Object.hasOwn(value, 'method')) return
    if (Object.hasOwn(value, 'result') === Object.hasOwn(value, 'error')) return
    replies.push(value)
  }
  if (media === 'application/json') {
    collect(text)
  } else {
    const parse = createSseParser((_event, data) => { if (data !== '') collect(data) })
    parse(text)
  }
  const rpcObj = replies[0]
  if (replies.length !== 1 || !rpcObj || (!isRecord(rpcObj.result) && !isRecord(rpcObj.error))) {
    return err({ kind: 'decode', status, code: 'invalid_rpc_response', message: '요청 ID와 일치하는 MCP 응답 한 건이 필요합니다.', retryable: false })
  }

  if (isRecord(rpcObj.error)) {
    return err({
      kind: 'validation',
      status: 200,
      code: String(rpcObj.error.code ?? 'mcp_error'),
      message: asString(rpcObj.error.message, `${toolName} 호출 실패`),
      retryable: false,
    })
  }

  const resultObj = isRecord(rpcObj.result) ? rpcObj.result : null
  const contentArr = resultObj && Array.isArray(resultObj.content) ? resultObj.content : []
  const textParts = contentArr
    .filter((c): c is Record<string, unknown> => isRecord(c) && c.type === 'text' && typeof c.text === 'string')
    .map((c) => c.text as string)
  const rawText = textParts.join('\n')
  const isError = resultObj?.isError === true

  let parsed: unknown = rawText
  if (rawText.trim().startsWith('{') || rawText.trim().startsWith('[')) {
    try {
      parsed = JSON.parse(rawText)
    } catch {
      parsed = rawText
    }
  }

  if (isError) {
    const errMsg = isRecord(parsed) && typeof parsed.error === 'string'
      ? parsed.error
      : rawText || `${toolName} 거절됨`
    return err({
      kind: 'validation',
      status: 200,
      code: 'tool_rejected',
      message: errMsg,
      retryable: false,
    })
  }

  return ok({ rawText, parsed })
}

// ── 1. Goals Closed-Sum Types & Strict Decoders ───────────────────────────

export type GoalResumablePhase = 'Executing' | 'Verifying' | 'Awaiting_confirmation'

export type GoalPhase =
  | 'Executing'
  | 'Verifying'
  | 'Awaiting_confirmation'
  | 'Blocked'
  | 'Paused'
  | 'Completed'
  | 'Dropped'

export const GOAL_PHASES: readonly GoalPhase[] = [
  'Executing',
  'Verifying',
  'Awaiting_confirmation',
  'Blocked',
  'Paused',
  'Completed',
  'Dropped',
] as const

export type GoalAction =
  | 'request_complete'
  | 'pause'
  | 'resume'
  | 'block'
  | 'unblock'
  | 'drop'
  | 'reopen'

export type GoalMeasure =
  | { readonly kind: 'count'; readonly noun: string; readonly total: number }
  | { readonly kind: 'quantity'; readonly unit: string; readonly direction: 'at_least' | 'at_most'; readonly target: number }
  | { readonly kind: 'done_when'; readonly condition: string }

export type GoalCriterionVerdict =
  | { readonly kind: 'pending'; readonly state: string; readonly detail: string | null }
  | { readonly kind: 'viable'; readonly reason: string }
  | { readonly kind: 'needs_revision'; readonly reason: string }
  | { readonly kind: 'unavailable'; readonly detail: string }

export interface GoalLinkedTaskRef {
  readonly id: string
  readonly title: string
  readonly status: TaskStatus
  readonly assignee: string | null
  readonly priority: number
}

export interface GoalItem {
  readonly id: string
  readonly title: string
  readonly phase: GoalPhase
  readonly resumePhase: GoalResumablePhase | null
  readonly priority: number
  readonly measure: GoalMeasure | null
  readonly measureText: string
  readonly procedure: string
  readonly dueDate: string | null
  readonly criterionRevision: string | null
  readonly criterionVerdict: GoalCriterionVerdict
  readonly lastReviewNote: string | null
  readonly verification: GoalProof | null
  readonly linkedTaskCount: Observed<number>
  readonly linkedTasks: readonly GoalLinkedTaskRef[]
  /** Open Gate approvals linked to this goal. Null when the payload has no
   *  count (the planning fallback does not send one). */
  readonly pendingApprovalCount: number | null
  readonly activity: GoalActivity
  readonly createdAt: string | null
  readonly updatedAt: string | null
}

/** Where `Query.goals` (`Graphql_api` `GoalActivitySource`) found the goal's
 *  newest activity (task, approval, runtime, goal_metadata, or several at the
 *  same instant). */
export type GoalActivitySource = 'task' | 'approval' | 'runtime' | 'goal_metadata' | 'multiple'

export type GoalActivity =
  /** `stagnationSeconds` is how long ago that activity was, measured by the
   *  server when it built the payload. */
  | { readonly kind: 'observed'; readonly source: GoalActivitySource; readonly lastActivityAt: string | null; readonly stagnationSeconds: number }
  /** The server looked and found no timestamped activity, or the lookup failed. */
  | { readonly kind: 'unavailable'; readonly detail: string | null }
  /** The payload carries no readable activity fields. */
  | { readonly kind: 'unknown' }

export function goalActivitySourceLabel(source: GoalActivitySource): string {
  switch (source) {
    case 'task': return 'Task'
    case 'approval': return '승인'
    case 'runtime': return 'Keeper 실행'
    case 'goal_metadata': return 'Goal 수정'
    case 'multiple': return '여러 곳'
  }
}

function parseResumablePhase(raw: unknown): GoalResumablePhase | null {
  if (typeof raw !== 'string') return null
  switch (raw.trim().toLowerCase()) {
    case 'executing':
      return 'Executing'
    case 'verifying':
      return 'Verifying'
    case 'awaiting_confirmation':
      return 'Awaiting_confirmation'
    default:
      return null
  }
}

/**
 * Strict Goal phase decoder per `docs/constitution.xml`:
 * - Refuses any Goal object carrying a legacy `status` property (`strict_parse_no_default`).
 * - Maps wire phase tokens to the exact 7-variant closed sum `GoalPhase`.
 * - Preserves `resume_phase` when `Paused` or `Blocked` and rejects it on active/terminal phases.
 */
export function decodeGoalPhaseStrict(
  raw: Record<string, unknown>,
): Result<{ phase: GoalPhase; resumePhase: GoalResumablePhase | null }, string> {
  if ('status' in raw && raw.status !== undefined) {
    return err('Goal 객체에 금지된 레거시 status 필드가 포함되어 있습니다 (phase만 허용).')
  }
  const rawPhase = asNonEmptyString(raw.phase)
  if (!rawPhase) {
    return err('Goal phase 필드가 비어 있습니다.')
  }
  const lower = rawPhase.toLowerCase()
  const rawResume = raw.resume_phase

  switch (lower) {
    case 'executing':
      if (rawResume !== undefined && rawResume !== null) {
        return err('Executing 상태에는 resume_phase가 없어야 합니다.')
      }
      return ok({ phase: 'Executing', resumePhase: null })
    case 'verifying':
      if (rawResume !== undefined && rawResume !== null) {
        return err('Verifying 상태에는 resume_phase가 없어야 합니다.')
      }
      return ok({ phase: 'Verifying', resumePhase: null })
    case 'awaiting_confirmation':
      if (rawResume !== undefined && rawResume !== null) {
        return err('Awaiting_confirmation 상태에는 resume_phase가 없어야 합니다.')
      }
      return ok({ phase: 'Awaiting_confirmation', resumePhase: null })
    case 'completed':
      if (rawResume !== undefined && rawResume !== null) {
        return err('Completed 상태에는 resume_phase가 없어야 합니다.')
      }
      return ok({ phase: 'Completed', resumePhase: null })
    case 'dropped':
      if (rawResume !== undefined && rawResume !== null) {
        return err('Dropped 상태에는 resume_phase가 없어야 합니다.')
      }
      return ok({ phase: 'Dropped', resumePhase: null })
    case 'paused':
    case 'blocked': {
      const rp = parseResumablePhase(rawResume)
      if (!rp) {
        return err(`${lower} 상태의 Goal에는 유효한 resume_phase가 필요합니다.`)
      }
      return ok({ phase: lower === 'paused' ? 'Paused' : 'Blocked', resumePhase: rp })
    }
    default:
      return err(`알 수 없는 Goal phase: ${rawPhase}`)
  }
}

export function validateNewGoalInput(input: {
  title: string
  measureKind: 'done_when' | 'count' | 'quantity'
  condition: string
  noun: string
  total: string
  unit: string
  direction: 'at_least' | 'at_most'
  target: string
  procedure: string
  priority: number
}): Result<{ title: string; measure: GoalMeasure; procedure: string; priority: number }, string> {
  const title = input.title.trim()
  if (!title) return err('목표 제목을 입력하세요.')
  const procedure = input.procedure.trim()
  if (!procedure) {
    return err('constitution.xml 규약상 비어 있지 않은 측정 절차(procedure)가 필수입니다.')
  }
  let measure: GoalMeasure
  if (input.measureKind === 'done_when') {
    const cond = input.condition.trim()
    if (!cond || cond.includes('\n')) {
      return err('완료 조건(done_when.condition)은 비어 있지 않은 한 줄 텍스트여야 합니다.')
    }
    measure = { kind: 'done_when', condition: cond }
  } else if (input.measureKind === 'count') {
    const noun = input.noun.trim()
    const total = Number(input.total)
    if (!noun || noun.includes('\n')) return err('개수 측정 단위(noun)를 한 줄로 입력하세요.')
    if (!Number.isSafeInteger(total) || total < 1) return err('목표 개수(total)는 1 이상의 정수여야 합니다.')
    measure = { kind: 'count', noun, total }
  } else {
    const unit = input.unit.trim()
    const target = Number(input.target)
    if (!unit || unit.includes('\n')) return err('수량 단위(unit)를 한 줄로 입력하세요.')
    if (!Number.isFinite(target)) return err('목표 수치(target)는 유한한 숫자여야 합니다.')
    measure = { kind: 'quantity', unit, direction: input.direction, target }
  }
  const priority = Number.isSafeInteger(input.priority) ? input.priority : 2
  return ok({ title, measure, procedure, priority })
}

export function availableGoalActions(phase: GoalPhase): readonly GoalAction[] {
  switch (phase) {
    case 'Executing':
      return ['request_complete', 'pause', 'block', 'drop']
    case 'Verifying':
      return ['pause', 'block', 'drop']
    case 'Awaiting_confirmation':
      return ['pause', 'block', 'drop']
    case 'Paused':
      return ['resume', 'drop']
    case 'Blocked':
      return ['unblock', 'drop']
    case 'Completed':
      return ['reopen']
    case 'Dropped':
      return ['reopen']
  }
}

export function goalPhaseLabel(phase: GoalPhase): string {
  switch (phase) {
    case 'Executing': return 'Executing'
    case 'Verifying': return 'Verifying'
    case 'Awaiting_confirmation': return 'Awaiting Confirmation'
    case 'Blocked': return 'Blocked'
    case 'Paused': return 'Paused'
    case 'Completed': return 'Completed'
    case 'Dropped': return 'Dropped'
  }
}

/** Whether a Goal in this phase is not finished yet. Completed and Dropped
 * are finished; a reopen starts it again. */
export function goalPhaseIsOpen(phase: GoalPhase): boolean {
  switch (phase) {
    case 'Executing':
    case 'Verifying':
    case 'Awaiting_confirmation':
    case 'Blocked':
    case 'Paused':
      return true
    case 'Completed':
    case 'Dropped':
      return false
  }
}

/** The goals a select offers: the open ones, plus the one it already holds
 *  when that goal has closed since it was picked, so the select still shows
 *  what it will send. */
export function goalSelectChoices<G extends Pick<GoalItem, 'id' | 'phase'>>(
  goals: readonly G[],
  selectedId: string,
): readonly G[] {
  return goals.filter((g) => goalPhaseIsOpen(g.phase) || g.id === selectedId)
}

/** A goal as a select option names it: the title, and a closed one says so. */
export function goalChoiceLabel(goal: Pick<GoalItem, 'title' | 'phase'>): string {
  return goalPhaseIsOpen(goal.phase) ? goal.title : `${goal.title} · 이미 닫힌 Goal`
}

export function goalPhaseTone(phase: GoalPhase): 'ok' | 'info' | 'warn' | 'err' | 'stalled' | 'idle' {
  return goalPhaseSemanticTone(phase)
}

export type VerificationLines =
  | { readonly kind: 'reported'; readonly lines: readonly string[] }
  | { readonly kind: 'unreported' }
  | { readonly kind: 'unavailable'; readonly reason: string | null }

function decodeVerificationLines(raw: unknown, error?: unknown, aggregateError?: string | null): VerificationLines {
  if (error != null) return { kind: 'unavailable', reason: asNonEmptyString(error) }
  if (raw == null) return { kind: 'unreported' }
  if (!isStringArray(raw)) {
    return { kind: 'unavailable', reason: '목록의 형식이 잘못되었습니다.' }
  }
  // Earlier servers reported one error for both lists and returned [] for a failed read.
  if (raw.length === 0 && error === undefined && aggregateError) return { kind: 'unavailable', reason: null }
  return { kind: 'reported', lines: raw }
}

export interface VerificationRequestItem {
  readonly requestId: string
  readonly taskId: string
  readonly taskTitle: string
  readonly submittedBy: string
  readonly createdAt: string | number | null
  readonly completionContract: VerificationLines
  readonly requiredArtifacts: VerificationLines
  readonly submittedEvidence: VerificationLines
  readonly evidenceProjectionError: string | null
  readonly review: ReviewObservation
}

export function decodeVerificationRequestItem(raw: unknown): VerificationRequestItem | null {
  if (!isRecord(raw)) return null
  const requestId = asNonEmptyString(raw.request_id)
  const taskId = asNonEmptyString(raw.task_id)
  if (!requestId || !taskId) return null
  const aggregateError = asNonEmptyString(raw.evidence_projection_error)
  return {
    requestId,
    taskId,
    taskTitle: asString(raw.task_title, taskId),
    submittedBy: asString(raw.submitted_by, 'unknown'),
    createdAt: typeof raw.created_at === 'string' || typeof raw.created_at === 'number' ? raw.created_at : null,
    completionContract: decodeVerificationLines(raw.completion_contract),
    requiredArtifacts: decodeVerificationLines(raw.required_artifacts, raw.required_artifacts_error, aggregateError),
    submittedEvidence: decodeVerificationLines(raw.submitted_evidence, raw.submitted_evidence_error, aggregateError),
    evidenceProjectionError: raw.required_artifacts_error === undefined || raw.submitted_evidence_error === undefined
      ? aggregateError : null,
    review: decodeReviewObservation(raw.review_observation),
  }
}

// ── 2. Tasks ──────────────────────────────────────────────────────────

export type TaskStatus =
  | 'Todo'
  | 'Claimed'
  | 'InProgress'
  | 'AwaitingVerification'
  | 'Done'
  | 'Cancelled'

export type TaskFilterChip =
  | 'all'
  | 'active'
  | 'rejected'
  | 'awaiting_verify'
  | 'todo'
  | 'unlinked'
  | 'done'
  | 'cancelled'

export interface TaskItem {
  readonly id: string
  readonly title: string
  readonly description: string | null
  readonly priority: number
  readonly status: TaskStatus
  readonly assignee: string | null
  readonly goalId: string | null
  readonly verificationId: string | null
  readonly createdAt: string | null
  readonly updatedAt: string | null
  readonly cancelledBy: string | null
  readonly cancelReason: string | null
  /** The Task's latest verdict, when it is a rejection nobody has answered;
   *  null otherwise. */
  readonly unansweredRejection: UnansweredRejection | null
  /** The Task's committed rejections that named flaws. */
  readonly flawRejections: TaskFlawRejections
  /** The note the last assignee left when it released the task. */
  readonly handoff: StoredHandoff
}

/** One flaw a rejection named: a short id and one line on what is wrong. */
export interface TaskFlaw {
  readonly id: string
  readonly description: string
}

/** How a rejection's flaws compare with the chain's baseline: the latest
 *  earlier rejection that came first or shrank. */
export type TaskFlawProgress =
  | { readonly kind: 'first' }
  | { readonly kind: 'shrunk' }
  /** `previous` holds the baseline's flaws. */
  | { readonly kind: 'not_shrinking'; readonly previous: readonly TaskFlaw[] }

/** Who committed a verdict. */
export type CompletionAuthorityKind = 'system_llm_agent' | 'human_operator'

/** A committed rejection that named flaws. */
export interface TaskFlawRejection {
  readonly verificationId: string
  readonly authorityKind: CompletionAuthorityKind
  readonly authorityActor: string
  /** In the order the rejection named them. */
  readonly flaws: readonly TaskFlaw[]
  readonly progress: TaskFlawProgress
  readonly rejectedAt: string
}

/** A Task's committed rejections that named flaws, oldest first. `rows` is
 *  empty while no rejection named one. */
export type TaskFlawRejections =
  | { readonly kind: 'read'; readonly rows: readonly TaskFlawRejection[] }
  /** The answer carries a list this dashboard does not read. */
  | { readonly kind: 'unreadable' }

/** Whether a rejection reached its producer's queue. */
export type RejectionDelivery = 'awaiting_delivery' | 'delivered'

/** A rejection the backlog still holds for a Task. It holds one from the
 *  verdict until the Task is submitted again, completed, cancelled, deleted
 *  or put back to Todo. */
export type UnansweredRejection =
  | {
      readonly kind: 'read'
      /** When the rejection was committed. */
      readonly committedAtMs: number
      /** `awaiting_delivery` until the rejection is written to the producer's
       *  Keeper queue. `delivered` says the queue holds it, not that it was read. */
      readonly delivery: RejectionDelivery
    }
  /** The row carries a rejection whose time or delivery did not read. */
  | { readonly kind: 'unreadable' }

export function parseTaskStatus(raw: unknown): TaskStatus | null {
  if (typeof raw === 'string') {
    switch (raw.trim().toLowerCase()) {
      case 'todo': return 'Todo'
      case 'claimed': return 'Claimed'
      case 'in_progress':
      case 'inprogress': return 'InProgress'
      case 'awaiting_verification':
      case 'awaitingverification': return 'AwaitingVerification'
      case 'done':
      case 'completed': return 'Done'
      case 'cancelled':
      case 'canceled': return 'Cancelled'
      default: return null
    }
  }
  if (isRecord(raw)) {
    const kind = asNonEmptyString(raw.status) ?? asNonEmptyString(raw.kind) ?? asNonEmptyString(raw.state)
    return kind ? parseTaskStatus(kind) : null
  }
  return null
}

export interface TaskFilterCounts {
  readonly all: number
  readonly active: number
  /** Tasks whose rejection nobody has answered. They are among `active` too. */
  readonly rejected: number
  readonly awaiting_verify: number
  readonly todo: number
  readonly unlinked: number
  readonly done: number
  readonly cancelled: number
}

export function computeTaskFilterCounts(tasks: readonly TaskItem[]): TaskFilterCounts {
  let active = 0
  let rejected = 0
  let awaitingVerify = 0
  let todo = 0
  let unlinked = 0
  let done = 0
  let cancelled = 0

  for (const t of tasks) {
    if (t.status === 'Claimed' || t.status === 'InProgress') active += 1
    else if (t.status === 'AwaitingVerification') awaitingVerify += 1
    else if (t.status === 'Todo') todo += 1
    else if (t.status === 'Done') done += 1
    else if (t.status === 'Cancelled') cancelled += 1

    if (t.goalId === null && t.status !== 'Done' && t.status !== 'Cancelled') {
      unlinked += 1
    }
    if (t.unansweredRejection !== null) rejected += 1
  }

  return {
    all: tasks.length,
    active,
    rejected,
    awaiting_verify: awaitingVerify,
    todo,
    unlinked,
    done,
    cancelled,
  }
}

export function filterTasksByChip(tasks: readonly TaskItem[], chip: TaskFilterChip): readonly TaskItem[] {
  switch (chip) {
    case 'all':
      return tasks
    case 'active':
      return tasks.filter((t) => t.status === 'Claimed' || t.status === 'InProgress')
    case 'rejected':
      return tasks.filter((t) => t.unansweredRejection !== null)
    case 'awaiting_verify':
      return tasks.filter((t) => t.status === 'AwaitingVerification')
    case 'todo':
      return tasks.filter((t) => t.status === 'Todo')
    case 'unlinked':
      return tasks.filter((t) => t.goalId === null && t.status !== 'Done' && t.status !== 'Cancelled')
    case 'done':
      return tasks.filter((t) => t.status === 'Done')
    case 'cancelled':
      return tasks.filter((t) => t.status === 'Cancelled')
  }
}

export function checkTaskGoalLinkable(
  task: TaskItem,
): Result<true, 'Already_assigned' | 'Task_finished'> {
  if (task.status === 'Done' || task.status === 'Cancelled') {
    return err('Task_finished')
  }
  if (task.goalId !== null) {
    return err('Already_assigned')
  }
  return ok(true)
}

// ── 3. Unified HITL Inbox Types ───────────────────────────────────────────

export interface ToolApprovalWait {
  readonly approvalId: string
  readonly toolCallId: string
  readonly keeper: string
  readonly tool: string
  readonly argsPreview: string
  readonly question: string
  readonly because: string | null
  /** Unix seconds; null when the row carries no readable time. */
  readonly askedAt: number | null
  readonly timeoutSec: number | null
  readonly revision: string
  /** Whether the server lets this session answer it: an Admin for an Operator Keeper, only the owner for a Person's Keeper. */
  readonly viewerCanAnswer: boolean
}

export type ToolApprovalTimeout =
  | { readonly kind: 'unknown' }
  | { readonly kind: 'unbounded' }
  | { readonly kind: 'pending'; readonly timeoutSec: number; readonly remainingSec: number }
  | { readonly kind: 'expired'; readonly timeoutSec: number; readonly overdueSec: number }

/** When the held call stops waiting. The registry times a wait out
 *  `timeout_sec` after it registers it, and `asked_at` is that moment.
 *  A null `timeoutSec` means the wait has no wall-clock expiry. */
export function toolApprovalTimeout(
  wait: Pick<ToolApprovalWait, 'askedAt' | 'timeoutSec'>,
  nowMs: number,
): ToolApprovalTimeout {
  if (wait.askedAt === null) return { kind: 'unknown' }
  if (wait.timeoutSec === null) return { kind: 'unbounded' }
  if (wait.timeoutSec < 0) return { kind: 'unknown' }
  const leftSec = wait.askedAt + wait.timeoutSec - nowMs / 1000
  return leftSec > 0
    ? { kind: 'pending', timeoutSec: wait.timeoutSec, remainingSec: leftSec }
    : { kind: 'expired', timeoutSec: wait.timeoutSec, overdueSec: -leftSec }
}

export interface AskChoiceItem {
  readonly choiceId: string
  readonly label: string
  readonly description: string | null
}

export interface AskQuestionItem {
  readonly questionId: string
  readonly header: string
  readonly prompt: string
  readonly mode: 'single' | 'multi'
  readonly freeTextHint: string | null
  readonly choices: readonly AskChoiceItem[]
}

export interface KeeperAskItem {
  readonly askId: string
  readonly keeper: string
  /** Unix seconds; null when the row carries no readable time. */
  readonly askedAt: number | null
  readonly context: string | null
  readonly returnsTo: KeeperAskReturnsTo
  readonly questions: readonly AskQuestionItem[]
  readonly revision: string
  /** Whether the server lets this session answer it: an Admin for an Operator Keeper, only the owner for a Person's Keeper. */
  readonly viewerCanAnswer: boolean
}

export interface GatePendingItem {
  readonly id: string
  readonly keeper: string
  readonly toolName: string
  /** Set when a Patchbay rule holds the call because of text others wrote. */
  readonly outsideText: OutsideTextQuestion | null
  /** Set when a patch's tool cable left the call to a person. */
  readonly cableHandover: KeeperApprovalCableHandover | null
  /** The whole input, with its secret values masked by the server. */
  readonly input: string | null
  readonly inputMasked: boolean
  /** The input as the call holds it. Null when nothing is masked, and for a reader that may not decide. */
  readonly originalInput: string | null
  readonly waitingSec: number | null
  /** Unix seconds when the row began to wait, from the row's own `requested_at`.
   *  `waitingSec` is derived from it when the server builds the payload and can go
   *  stale when that payload is cached, so this is the authoritative time. */
  readonly requestedAt: number | null
  /** Null when the row's phase is missing or not a current variant. */
  readonly phase: ApprovalQueuePhase | null
  /** The server's word that no judge will answer this row. */
  readonly waitsForPerson: boolean
  readonly disposition: KeeperSummaryAttemptDisposition | null
  readonly inputHash?: string | null
  readonly exactAttempt?: KeeperExactAttemptState | null
  readonly sequence: number
  readonly taskId: string | null
  readonly goalId: string | null
  readonly summaryText: string | null
  readonly rationale: string | null
  readonly keyQuestions: readonly string[]
}

export interface GateResolvedAuditRow {
  readonly id: string
  readonly keeper: string
  readonly toolName: string
  readonly decision: 'approve' | 'reject'
  /** Null when the row does not say who decided. */
  readonly decisionSource: GateDecisionSource | null
  readonly reason: string | null
  readonly actor: string | null
  readonly resolvedAt: string
}

export interface ScheduleFailureItem {
  readonly scheduleId: string
  readonly scheduleInstanceId: string | null
  readonly attemptId: string | null
  readonly summary: string | null
  readonly target: string | null
  readonly error: string
  readonly failedAt: string | null
  readonly failureLabel: string
}

/** `waitingSinceMs` is when the item began to wait, in ms since the epoch,
 *  and null when its row carries no time to count from. */
export type InboxEntry =
  | { readonly kind: 'tool_approval'; readonly key: string; readonly waitingSinceMs: number | null; readonly item: ToolApprovalWait }
  | { readonly kind: 'keeper_ask'; readonly key: string; readonly waitingSinceMs: number | null; readonly item: KeeperAskItem }
  | { readonly kind: 'channel_gate'; readonly key: string; readonly waitingSinceMs: number | null; readonly item: GatePendingItem }
  | { readonly kind: 'goal_confirmation'; readonly key: string; readonly waitingSinceMs: number | null; readonly goal: AwaitingGoal }
  | { readonly kind: 'schedule_failure'; readonly key: string; readonly waitingSinceMs: number | null; readonly item: ScheduleFailureItem }

// ── 4. Candle Ledger & Decimal-String Milli Parsers (`#36`) ───────────────

export function parseCandleMilli(raw: unknown): number | null {
  if (typeof raw === 'number') {
    return Number.isFinite(raw) ? raw : null
  }
  if (typeof raw === 'string') {
    const trimmed = raw.trim()
    if (!trimmed || !/^-?\d+(?:\.\d+)?$/.test(trimmed)) return null
    const parsed = Number(trimmed)
    return Number.isFinite(parsed) ? parsed : null
  }
  return null
}

export function formatMilliCandles(raw: unknown): string {
  const input = typeof raw === 'string' || typeof raw === 'number' ? raw : null
  const obs = formatMilliCandleObserved(input)
  return obs.kind === 'value' ? obs.data : '없음'
}

export interface CandleBalanceRow {
  readonly keeper: string
  readonly balanceMilli: number
  readonly balanceMilliRaw: string
  readonly decayedMilli: number | null
  readonly decayedMilliRaw: string
  readonly lastEventUnix: number | null
  readonly ownedItems: readonly string[]
  readonly equipped: Readonly<Record<PortraitSlot, string | null>>
}

export interface CandleDiagnosticItem {
  readonly goalId: string
  readonly title: string | null
  readonly kind: string
  readonly reason: string | null
  readonly observation: string
  readonly linkedTaskCount: number
  readonly candidateTaskCount: number | null
  readonly candidateKeeperCount: number | null
  readonly atUnix: number
  readonly diagnosticHint: string
}

export interface CandleEventRow {
  readonly seq: number
  readonly atUnix: number
  readonly atRfc3339: string
  readonly kind: string
  readonly raw: Record<string, unknown>
}

export interface CandleLedgerData {
  readonly ledgerState: 'missing' | 'present'
  readonly totalEvents: number
  readonly balanceError: string | null
  readonly policy: {
    readonly configuration: string
    readonly disabledReason: string | null
    readonly pricingMode: string
    readonly halfLifeMode: 'off' | 'decay'
    readonly halfLifeHours: number | null
    readonly halfLifeSec: number | null
  }
  readonly supply: {
    readonly issuedMilli: number | null
    readonly issuedMilliRaw: string
    readonly burnedMilli: number | null
    readonly burnedMilliRaw: string
    readonly circulatingMilli: number | null
    readonly circulatingMilliRaw: string
    readonly totalSupplyMilli: number | null
    readonly totalSupplyMilliRaw: string
    readonly activeKeepers: number
  }
  readonly balances: readonly CandleBalanceRow[]
  readonly diagnostics: {
    readonly unattributedCount: number
    readonly backlogFencedCount: number
    readonly zeroLinkedTasksGoals: number
    readonly heldWindowsCount: number
    readonly items: readonly CandleDiagnosticItem[]
  }
  readonly recentEvents: readonly CandleEventRow[]
}

export interface CandleTrendSeries {
  readonly timestamps: number[]
  readonly cumulativeIssued: number[]
  readonly decayedSupply: number[]
}

export function buildCandleTrendSeries(ledger: CandleLedgerData): CandleTrendSeries {
  const ordered = [...ledger.recentEvents].sort((a, b) => a.atUnix - b.atUnix || a.seq - b.seq)
  if (ordered.length === 0) {
    return { timestamps: [], cumulativeIssued: [], decayedSupply: [] }
  }
  const halfLifeSec = ledger.policy.halfLifeMode === 'decay' ? ledger.policy.halfLifeSec : null
  const timestamps: number[] = []
  const cumulativeIssued: number[] = []
  const decayedSupply: number[] = []

  let cumIssuedMilli = 0
  let decayedMilli = 0
  let prevUnix = ordered[0]!.atUnix

  for (const ev of ordered) {
    const dt = Math.max(0, ev.atUnix - prevUnix)
    if (halfLifeSec && halfLifeSec > 0 && dt > 0) {
      decayedMilli *= Math.pow(0.5, dt / halfLifeSec)
    }
    prevUnix = ev.atUnix

    const kind = ev.kind.toLowerCase()
    const totalMilli =
      parseCandleMilli(ev.raw.total_milli)
      ?? parseCandleMilli(ev.raw.amount_milli)
      ?? (Array.isArray(ev.raw.allocations)
        ? ev.raw.allocations.reduce<number>((sum, item) => {
            if (!isRecord(item)) return sum
            return sum + (parseCandleMilli(item.amount_milli) ?? 0)
          }, 0)
        : 0)

    if (kind === 'paid' || kind === 'candle_paid' || kind === 'granted' || kind === 'candle_granted') {
      cumIssuedMilli += totalMilli
      decayedMilli += totalMilli
    } else if (kind === 'purchased' || kind === 'candle_purchased' || kind === 'burned') {
      decayedMilli = Math.max(0, decayedMilli - totalMilli)
    }

    const lastIdx = timestamps.length - 1
    if (lastIdx >= 0 && timestamps[lastIdx] === ev.atUnix) {
      cumulativeIssued[lastIdx] = Number((cumIssuedMilli / 1000).toFixed(3))
      decayedSupply[lastIdx] = Number((decayedMilli / 1000).toFixed(3))
    } else {
      timestamps.push(ev.atUnix)
      cumulativeIssued.push(Number((cumIssuedMilli / 1000).toFixed(3)))
      decayedSupply.push(Number((decayedMilli / 1000).toFixed(3)))
    }
  }

  return { timestamps, cumulativeIssued, decayedSupply }
}
