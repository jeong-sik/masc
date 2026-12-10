/**
 * `2 Work > Unified Inbox` Tab (`inbox-tab.ts`)
 *
 * - Single authoritative HITL surface combining Tool Approvals, Keeper Asks,
 *   Channel Gate, Goal Confirmations, failed schedule dispatches, and 24h Decisions Audit Log (`DataTable`).
 * - Role-gated under unified RBAC (`canAccessMemberWorkspace` for inbox reads & asks, `canAccessAdmin` for tool approvals & goal confirmations).
 * - Strict `decodeGoalConfirmation()` + per-effect `AbortController` race guard.
 * - Full Keeper Ask draft clearing (text clear + deselecting last multi-choice cleanly clears the question draft).
 * - EVERY Approve / Deny / Answer / Confirm mutation strictly wrapped in `TargetLockedAction`.
 */

import { html } from '../../lib/html'
import {
  Fragment,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { graphql, readInlineData } from 'relay-runtime'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, type Result } from '../../lib/result'
import type { InboxGoalConfirmation_goal$key } from '../../__generated__/InboxGoalConfirmation_goal.graphql'
import type { InboxGoalConfirmationsQuery } from '../../__generated__/InboxGoalConfirmationsQuery.graphql'
import { mapRelayGoalToItem, relayGoalStoreUnavailableError } from './planning-relay'
import {
  activeWorkspaceId,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from '../../core/auth'
import {
  extractObserverTopics,
  markViewSynced,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { useLateRead } from '../../core/late-read'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet, apiMutate } from '../../core/transport'
import { ok } from '../../lib/result'
import { decodeScheduleFailures, decodeSchedulesResponse, schedulePagePath } from './schedule-observation'
import { refreshPendingHitl, visibleInboxAsk } from '../../shell/shell-state'
import { decodeAskAnswerRefusal, readAskAnswerRecorded } from '../../api/keeper-asks'
import { readKeeperToolApprovals } from '../../api/keeper-tool-approvals'
import {
  decodeGateQueueStrict,
  decodeKeeperAsksWire,
  readGateUnavailableReason,
} from '../../api/hitl-decoders'
import {
  decodeApprovalQueuePhase,
  normalizeKeeperExactAttempt,
  normalizeKeeperSummaryAttemptDisposition,
} from '../../api/board'
import {
  decodeGateJudgeLane,
  deleteGateApprovalRule,
  normalizeGateDecisionSource,
  retryGateAutoJudge,
  setExternalGateMode,
  setGateMode,
} from '../../api/dashboard-gate'
import { approvalPhaseView, decisionSourceBadge, gateDecisionLabel, judgeLaneText } from '../../lib/gate-approval-labels'
import { orderByWait, QueueWait, waitingSinceAskedAt, waitingSinceGateRead } from './inbox-queue'
import { formatDuration, formatRelativeTime } from '../../lib/format-time'
import type {
  ApprovalQueuePhase,
  GateJudgeLane,
  GateMode,
  KeeperApprovalRule,
  KeeperBlockedSummaryAttemptDisposition,
} from '../../types/gate'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { LinkedItemAbsent, MasterDetail } from '../../components/primitives/master-detail'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { ApprovalInputPreview, readGatePayload } from './approval-input-preview'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { VirtualList } from '../../components/primitives/virtual-list'
import {
  asFiniteNumber,
  asNonEmptyString,
  asSafeInt,
  decodeGoalConfirmation,
  isRecord,
  readWorkspacePrecondition,
  type GatePendingItem,
  type GateResolvedAuditRow,
  type GoalConfirmationEvidence,
  type GoalItem,
  type InboxEntry,
  type KeeperAskItem,
  type ScheduleFailureItem,
  toolApprovalTimeout,
  type ToolApprovalWait,
  type WorkspaceViewProps,
} from './types'
import { ROUTE, entityPath } from '../../routes/paths'

type InboxSource = InboxEntry['kind']
type InboxFilter = 'all' | InboxSource | 'audit'
const allInboxSources: readonly InboxSource[] = ['tool_approval', 'keeper_ask', 'channel_gate', 'goal_confirmation', 'schedule_failure']
// One array for every render: the load and the effects below are keyed on which sources a
// session may read, and a new empty array each render would start them again without end.
const noInboxSources: readonly InboxSource[] = []
const emptyRows: readonly never[] = []

type AskAnswerDraft =
  | { readonly kind: 'chose'; readonly choiceIds: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }

type GoalEvidenceRead = {
  readonly epoch: number
  readonly goalId: string
  readonly planning: Observed<readonly GoalItem[]>
  readonly evidence: GoalConfirmationEvidence | null
} & (
  | { readonly kind: 'loading' }
  | { readonly kind: 'value'; readonly evidence: GoalConfirmationEvidence }
  | { readonly kind: 'failed'; readonly reason: string }
)

/** A wait without a tool call id names no call an operator could answer, so it is not listed. */
async function readToolApprovalWaits(signal: AbortSignal): Promise<Result<ToolApprovalWait[], ApiError>> {
  const res = await readKeeperToolApprovals({ signal })
  if (!res.ok) return res
  const waits: ToolApprovalWait[] = []
  for (const row of res.value) {
    if (!row.toolCallId) continue
    waits.push({
      approvalId: row.approvalId,
      toolCallId: row.toolCallId,
      keeper: row.keeper,
      tool: row.tool || 'tool',
      argsPreview: row.args || '{}',
      question: row.question,
      because: row.because || null,
      askedAt: row.askedAt,
      timeoutSec: row.timeoutSec,
      revision: row.revision,
    })
  }
  return ok(waits)
}

function decodeKeeperAsks(raw: unknown): KeeperAskItem[] {
  const decoded = decodeKeeperAsksWire(raw)
  if (!decoded.ok) throw new Error(decoded.error)
  const out: KeeperAskItem[] = []
  for (const ask of decoded.asks) {
    if (ask.questions.length === 0) continue
    out.push({
      askId: ask.askId,
      keeper: ask.keeper,
      askedAt: ask.askedAt,
      context: ask.context,
      questions: ask.questions.map((q) => ({
        questionId: q.questionId,
        header: q.header,
        prompt: q.prompt,
        mode: q.mode,
        allowFreeText: q.allowFreeText,
        freeTextHint: q.freeTextHint,
        choices: q.choices.map((c) => ({
          choiceId: c.choiceId,
          label: c.label,
          description: c.description,
        })),
      })),
      revision: ask.revision,
    })
  }
  return out
}

function decodeDecisionKind(v: unknown): GateResolvedAuditRow['decision'] | null {
  switch (v) {
    case 'approve':
    case 'reject':
      return v
    default:
      return null
  }
}

/** One `recent_resolved` row (audit.ml resolved_approval_json_of_audit_event). */
function decodeResolvedAuditRow(row: unknown): GateResolvedAuditRow | null {
  if (!isRecord(row)) return null
  const id = asNonEmptyString(row.id)
  const keeper = asNonEmptyString(row.keeper_name)
  const toolName = asNonEmptyString(row.tool_name)
  const decision = decodeDecisionKind(row.decision_kind)
  const seconds = asFiniteNumber(row.resolved_at)
  const date = seconds === null || seconds < 0 ? null : new Date(seconds * 1000)
  if (!id || !keeper || !toolName || decision === null || date === null || Number.isNaN(date.getTime())) return null
  // audit.ml: an approve carries no reason, a reject must carry one.
  const reason = asNonEmptyString(row.decision_reason)
  const reasonFits = decision === 'approve'
    ? row.decision_reason === null
    : reason !== null
  if (!reasonFits) return null
  return {
    id,
    keeper,
    toolName,
    decision,
    decisionSource: normalizeGateDecisionSource(row.decision_source),
    reason,
    actor: asNonEmptyString(row.actor),
    resolvedAt: date.toISOString(),
  }
}

const GATE_MODES: readonly GateMode[] = ['manual', 'auto_judge', 'always_allow']

function parseGateModeValue(raw: unknown): GateMode | null {
  return GATE_MODES.find((mode) => mode === raw) ?? null
}

/** A Gate mode in the words a person reads; the server keeps its own name. */
function gateModeLabel(mode: GateMode): string {
  switch (mode) {
    case 'manual': return '사람이 하나씩 승인해요'
    case 'auto_judge': return '판정 모델이 승인할지 정해요'
    case 'always_allow': return '모두 자동으로 허용해요'
  }
}

function isBlockedDisposition(
  disposition: GatePendingItem['disposition'],
): disposition is KeeperBlockedSummaryAttemptDisposition {
  return disposition !== null
    && (disposition.code === 'identity_unbound'
      || disposition.code === 'persistence_uncertain'
      || disposition.code === 'pre_worker_unavailable')
}

function decodeApprovalRuleRow(raw: unknown): KeeperApprovalRule | null {
  if (!isRecord(raw)) return null
  const id = asNonEmptyString(raw.id)
  const keeperName = asNonEmptyString(raw.keeper_name)
  const toolName = asNonEmptyString(raw.tool_name)
  const requestFingerprint = asNonEmptyString(raw.request_fingerprint)
  const createdBy = raw.created_by === null ? '' : asNonEmptyString(raw.created_by)
  const sourceApprovalId = raw.source_approval_id === null ? '' : asNonEmptyString(raw.source_approval_id)
  const createdAt = asFiniteNumber(raw.created_at)
  const expiresAt = raw.expires_at === null ? null : asFiniteNumber(raw.expires_at)
  if (
    !id
    || !keeperName
    || !toolName
    || !requestFingerprint
    || createdBy === null
    || sourceApprovalId === null
    || createdAt === null
    || (raw.expires_at !== null && expiresAt === null)
  ) {
    return null
  }
  return {
    id,
    keeper_name: keeperName,
    tool_name: toolName,
    request_fingerprint: requestFingerprint,
    created_at: createdAt,
    created_by: createdBy,
    source_approval_id: sourceApprovalId,
    expires_at: expiresAt,
  }
}

function decodeGateModeEntry(raw: unknown): { mode: GateMode | null; error: string | null } {
  if (!isRecord(raw)) return { mode: null, error: null }
  const mode = parseGateModeValue(raw.mode)
  const state = typeof raw.state === 'string' ? raw.state : null
  if (state !== null && state !== 'ready') {
    const detail = asNonEmptyString(raw.read_error) ?? asNonEmptyString(raw.reason) ?? state
    return { mode, error: `${state}: ${detail}` }
  }
  return { mode, error: null }
}

export function decodeGatePayload(raw: unknown): {
  pending: GatePendingItem[]
  resolved: GateResolvedAuditRow[]
  approvalRules: KeeperApprovalRule[]
  rulesError: string | null
  gateMode: GateMode | null
  gateModeError: string | null
  externalGateMode: GateMode | null
  externalGateModeError: string | null
  queueError: string | null
  auditError: string | null
  auditPartial: boolean
  /** Null when the payload has no readable `hitl.judge_lane`. */
  judgeLane: GateJudgeLane | null
} {
  if (!isRecord(raw)) throw new Error('Channel Gate 응답 형식이 잘못되었습니다.')
  const queueDecoded = decodeGateQueueStrict(raw)
  const queueError = queueDecoded.ok ? null : queueDecoded.error
  let auditError = readGateUnavailableReason(raw.recent_resolved_state)
    ?? (Array.isArray(raw.recent_resolved) ? null : '응답에서 결정 이력을 확인할 수 없습니다.')
  const pending: GatePendingItem[] = queueDecoded.ok
    ? queueDecoded.rows.map((item) => {
        const row = item.raw
        const sumStatus = isRecord(row.summary_status) ? row.summary_status : null
        const sumObj = sumStatus && isRecord(sumStatus.summary) ? sumStatus.summary : null
        return {
          id: item.id,
          keeper: item.keeper,
          toolName: item.toolName,
          inputPreview: typeof row.input_preview === 'string' && row.input_preview.trim()
            ? row.input_preview : (row.input === undefined ? null : JSON.stringify(row.input)),
          waitingSec: item.waitingSec,
          requestedAt: item.requestedAt,
          phase: decodeApprovalQueuePhase(row.phase),
          disposition: normalizeKeeperSummaryAttemptDisposition(row.summary_attempt_disposition),
          inputHash: asNonEmptyString(row.input_hash),
          exactAttempt: normalizeKeeperExactAttempt(row.exact_attempt),
          sequence: item.sequence,
          taskId: asNonEmptyString(row.task_id),
          goalId: asNonEmptyString(row.goal_id),
          summaryText: sumObj ? asNonEmptyString(sumObj.context_summary) : null,
          rationale: sumObj ? asNonEmptyString(sumObj.rationale) : null,
          keyQuestions: Array.isArray(sumObj?.key_questions)
            ? sumObj.key_questions.flatMap((question) => typeof question === 'string' && question.trim() ? [question] : [])
            : [],
        }
      })
    : []
  let resolved: GateResolvedAuditRow[] = []
  if (auditError === null && Array.isArray(raw.recent_resolved)) {
    for (const row of raw.recent_resolved) {
      const decoded = decodeResolvedAuditRow(row)
      if (decoded === null) {
        auditError = '결정 이력에 서버 계약과 다른 줄이 있어요(id·keeper_name·tool_name·decision_kind·resolved_at).'
        resolved = []
        break
      }
      resolved.push(decoded)
    }
  }
  const page = isRecord(raw.recent_resolved_page) ? raw.recent_resolved_page : null
  const auditPartial = page?.truncated === true || page?.scan_exhausted === true
  const hitlRec = isRecord(raw.hitl) ? raw.hitl : null
  const lane = hitlRec ? decodeGateJudgeLane(hitlRec.judge_lane) : null
  const judgeLane = lane?.ok ? lane.lane : null
  const wsModeDecoded = decodeGateModeEntry(hitlRec?.gate_mode)
  const extModeDecoded = decodeGateModeEntry(hitlRec?.external_gate_mode)
  let rulesError = readGateUnavailableReason(raw.approval_rules_state)
  let approvalRules: KeeperApprovalRule[] = []
  if (rulesError === null && Array.isArray(raw.approval_rules)) {
    for (const entry of raw.approval_rules) {
      const decoded = decodeApprovalRuleRow(entry)
      if (decoded === null) {
        rulesError = '승인 규칙에 서버 계약과 다른 줄이 있어요(id·keeper_name·tool_name·request_fingerprint·created_by·source_approval_id·created_at·expires_at).'
        approvalRules = []
        break
      }
      approvalRules.push(decoded)
    }
  }
  return {
    pending,
    resolved,
    approvalRules,
    rulesError,
    gateMode: wsModeDecoded.mode,
    gateModeError: wsModeDecoded.error,
    externalGateMode: extModeDecoded.mode,
    externalGateModeError: extModeDecoded.error,
    queueError,
    auditError,
    auditPartial,
    judgeLane,
  }
}

const inboxGoalConfirmationFragment = graphql`
  fragment InboxGoalConfirmation_goal on Goal @inline {
    goalId
    criterionRevision
    title
    measure {
      __typename
      ... on GoalCountMeasure {
        noun
        total
      }
      ... on GoalQuantityMeasure {
        unit
        direction
        target
      }
      ... on GoalDoneWhenMeasure {
        condition
      }
    }
    procedure
    dueDate
    priority
    phase {
      kind
      resumePhase
    }
    lastReviewNote
    createdAt
    updatedAt
    criterionReview {
      __typename
      ... on GoalCriterionReviewViable {
        reason
      }
      ... on GoalCriterionReviewNeedsRevision {
        reason
      }
      ... on GoalCriterionReviewUnavailable {
        detail
      }
      ... on GoalCriterionReviewExecutionUnknown {
        detail
      }
      ... on GoalCriterionReviewPending {
        detail
      }
      ... on GoalCriterionReviewDeferred {
        detail
      }
      ... on GoalCriterionReviewUnchecked {
        unchecked
      }
      ... on GoalCriterionReviewDispatching {
        dispatching
      }
      ... on GoalCriterionReviewJudgmentPending {
        judgmentPending
      }
      ... on GoalCriterionReviewSuperseded {
        superseded
      }
    }
    verification {
      __typename
      ... on GoalVerificationLedgerError {
        detail
      }
      ... on GoalVerificationRecord {
        completion {
          __typename
          ... on GoalCompletionIdle {
            idle
          }
          ... on GoalProofPending {
            requestId
            requestedAt
            criterion {
              revision
              title
              procedure
              measure {
                __typename
                ... on GoalCountMeasure { noun total }
                ... on GoalQuantityMeasure { unit direction target }
                ... on GoalDoneWhenMeasure { condition }
              }
            }
          }
          ... on GoalProofProven {
            verdict {
              requestId
              verificationRunId
              actor
              evidence {
                __typename
                ... on EvidenceArtifact { reference }
                ... on EvidenceBoardPost { reference }
                ... on EvidenceFusionRun { reference }
                ... on EvidenceNote { reference }
                ... on EvidenceTask { reference }
                ... on EvidenceUnresolvable { reference }
              }
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
            timing {
              __typename
              ... on GoalConfirmationAwaitingTiming {
                creationToProofSeconds
                provenAt
              }
              ... on GoalConfirmationCompletedTiming {
                creationToProofSeconds
                proofToConfirmationSeconds
              }
            }
          }
          ... on GoalProofRefuted {
            reason
            verdict {
              requestId
              verificationRunId
              actor
              evidence {
                __typename
                ... on EvidenceArtifact { reference }
                ... on EvidenceBoardPost { reference }
                ... on EvidenceFusionRun { reference }
                ... on EvidenceNote { reference }
                ... on EvidenceTask { reference }
                ... on EvidenceUnresolvable { reference }
              }
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
          }
          ... on GoalHumanConfirmed {
            operatorId
            confirmedAt
            verdict {
              requestId
              verificationRunId
              actor
              evidence {
                __typename
                ... on EvidenceArtifact { reference }
                ... on EvidenceBoardPost { reference }
                ... on EvidenceFusionRun { reference }
                ... on EvidenceNote { reference }
                ... on EvidenceTask { reference }
                ... on EvidenceUnresolvable { reference }
              }
              recordedAt
              criterion {
                revision
                title
                procedure
                measure {
                  __typename
                  ... on GoalCountMeasure { noun total }
                  ... on GoalQuantityMeasure { unit direction target }
                  ... on GoalDoneWhenMeasure { condition }
                }
              }
            }
            timing {
              __typename
              ... on GoalConfirmationAwaitingTiming {
                creationToProofSeconds
                provenAt
              }
              ... on GoalConfirmationCompletedTiming {
                creationToProofSeconds
                proofToConfirmationSeconds
              }
            }
          }
          ... on GoalStaleCriterion {
            historicalCompletion {
              __typename
              ... on GoalProofPending {
                requestId
                requestedAt
                criterion {
                  revision
                  title
                  procedure
                  measure {
                    __typename
                    ... on GoalCountMeasure { noun total }
                    ... on GoalQuantityMeasure { unit direction target }
                    ... on GoalDoneWhenMeasure { condition }
                  }
                }
              }
              ... on GoalHistoricalProofProven {
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence {
                    __typename
                    ... on EvidenceArtifact { reference }
                    ... on EvidenceBoardPost { reference }
                    ... on EvidenceFusionRun { reference }
                    ... on EvidenceNote { reference }
                    ... on EvidenceTask { reference }
                    ... on EvidenceUnresolvable { reference }
                  }
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
              ... on GoalProofRefuted {
                reason
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence {
                    __typename
                    ... on EvidenceArtifact { reference }
                    ... on EvidenceBoardPost { reference }
                    ... on EvidenceFusionRun { reference }
                    ... on EvidenceNote { reference }
                    ... on EvidenceTask { reference }
                    ... on EvidenceUnresolvable { reference }
                  }
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
              ... on GoalHistoricalHumanConfirmed {
                operatorId
                confirmedAt
                verdict {
                  requestId
                  verificationRunId
                  actor
                  evidence {
                    __typename
                    ... on EvidenceArtifact { reference }
                    ... on EvidenceBoardPost { reference }
                    ... on EvidenceFusionRun { reference }
                    ... on EvidenceNote { reference }
                    ... on EvidenceTask { reference }
                    ... on EvidenceUnresolvable { reference }
                  }
                  recordedAt
                  criterion {
                    revision
                    title
                    procedure
                    measure {
                      __typename
                      ... on GoalCountMeasure { noun total }
                      ... on GoalQuantityMeasure { unit direction target }
                      ... on GoalDoneWhenMeasure { condition }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
`

const inboxGoalConfirmationsQuery = graphql`
  query InboxGoalConfirmationsQuery {
    planning {
      __typename
      ... on PlanningSnapshot {
        goals {
          ...InboxGoalConfirmation_goal
        }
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
    }
  }
`

async function readAwaitingGoalsRelay(signal: AbortSignal): Promise<Result<GoalItem[], ApiError>> {
  const res = await fetchRelayQuery<InboxGoalConfirmationsQuery>(inboxGoalConfirmationsQuery, {}, { signal })
  if (!res.ok) return res
  const planning = res.value.planning
  try {
    if (planning.__typename === 'GoalStoreUnavailable') {
      const cause = relayGoalStoreUnavailableError(planning)
      return err({
        kind: 'decode',
        status: 200,
        code: 'goal_store_unavailable',
        message: cause.message,
        retryable: false,
        cause,
      })
    }
    if (planning.__typename !== 'PlanningSnapshot') {
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_planning_union',
        message: '계획 응답에서 Goal 목록을 확인할 수 없습니다.',
        retryable: false,
      })
    }
    const goals: GoalItem[] = []
    for (const ref of planning.goals) {
      const row = readInlineData<InboxGoalConfirmation_goal$key>(inboxGoalConfirmationFragment, ref)
      const item = mapRelayGoalToItem(row)
      if (item.phase === 'Awaiting_confirmation') goals.push(item)
    }
    return ok(goals)
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : '계획 응답에서 Goal 목록을 확인할 수 없습니다.'
    return err({
      kind: 'decode',
      status: 200,
      code: 'decode_failed',
      message,
      retryable: false,
      cause,
    })
  }
}

const inboxReads = {
  tool_approval: {
    key: 'work:inbox:tool-approvals',
    label: '도구 승인',
    path: '/graphql',
    topics: ['approval', 'tool_approval', 'keeper_tool_approval_waits_changed', 'keeper_waiting_inventory_changed'],
    decode: (): ToolApprovalWait[] => {
      throw new Error('tool_approval reads via readToolApprovalWaits')
    },
  },
  keeper_ask: {
    key: 'work:inbox:keeper-asks',
    label: 'Keeper 질문',
    path: '/api/v1/keepers/asks?include_resolved=false',
    topics: ['ask', 'keeper_ask', 'keeper_asks_changed', 'keeper_waiting_inventory_changed'],
    decode: decodeKeeperAsks,
  },
  channel_gate: {
    key: 'work:inbox:channel-gate',
    label: 'Channel Gate 대기열',
    path: '/api/v1/dashboard/gate',
    topics: ['gate', 'approval:pending', 'approval:resolved', 'approval:summary_updated'],
    decode: decodeGatePayload,
  },
  goal_confirmation: {
    key: 'work:inbox:goal-confirmations',
    label: 'Goal 완료 확인',
    path: '/graphql',
    topics: ['goal', 'goals', 'planning', 'goal_projection_changed', 'pending_confirms_changed'],
    decode: (): GoalItem[] => {
      throw new Error('goal_confirmation reads via readAwaitingGoalsRelay')
    },
  },
  schedule_failure: {
    key: 'work:inbox:schedule-failures',
    label: '예약 전달 실패',
    path: schedulePagePath(false, ''),
    topics: ['schedules', 'schedule_store_changed', 'scheduled_automation_changed', 'scheduled_automation'],
    decode: decodeScheduleFailures,
  },
}

export function gatePhaseLabel(phase: ApprovalQueuePhase | null): string {
  return phase === null ? '● 단계 확인 불가' : approvalPhaseView(phase).label
}

export function gateDispositionText(disposition: GatePendingItem['disposition']): string {
  if (disposition === null) return '확인 불가'
  return 'operator_detail' in disposition ? `${disposition.code} · ${disposition.operator_detail}` : disposition.code
}

export function toolApprovalTimeoutText(wait: Pick<ToolApprovalWait, 'askedAt' | 'timeoutSec'>, nowMs: number): string {
  const timeout = toolApprovalTimeout(wait, nowMs)
  switch (timeout.kind) {
    case 'unknown':
      return '대기 한도 확인 불가'
    case 'pending':
      return `${formatDuration(timeout.remainingSec)} 뒤 시간 초과 (대기 한도 ${formatDuration(timeout.timeoutSec)})`
    case 'expired':
      return `${formatDuration(timeout.overdueSec)} 전에 대기 한도 지남 (대기 한도 ${formatDuration(timeout.timeoutSec)})`
  }
}

const keyPrefixBySource: Readonly<Record<InboxSource, string>> = {
  tool_approval: 'tool', keeper_ask: 'ask', channel_gate: 'gate', goal_confirmation: 'goal', schedule_failure: 'schedule',
}

function inboxEventTarget(source: InboxSource, payload: Record<string, unknown>): string | null {
  switch (source) {
    case 'tool_approval':
      return asNonEmptyString(payload.approval_id) ?? asNonEmptyString(payload.tool_call_id)
    case 'keeper_ask':
      return asNonEmptyString(payload.ask_id)
    case 'channel_gate':
      return asNonEmptyString(payload.id)
    case 'goal_confirmation':
      return asNonEmptyString(payload.goal_id) ?? asNonEmptyString(payload.id)
    case 'schedule_failure':
      return asNonEmptyString(payload.schedule_id)
  }
}

async function readAllScheduleFailures(signal: AbortSignal) {
  const failures: ScheduleFailureItem[] = []
  const cursors = new Set<string>()
  let cursor: string | null = null
  do {
    const path = schedulePagePath(false, '', cursor)
    const response = await apiGet<unknown>(path, { signal })
    if (!response.ok) return response
    failures.push(...decodeScheduleFailures(response.value))
    const page = decodeSchedulesResponse(response.value)
    if (page.state === 'unavailable') throw new Error(page.reason)
    cursor = page.nextCursor
    if (cursor !== null) {
      if (cursors.has(cursor)) throw new Error('예약 목록 커서가 반복되어 전체 실패 목록을 확인할 수 없습니다.')
      cursors.add(cursor)
    }
  } while (cursor !== null)
  return ok(failures)
}

function refreshInboxSource(source: InboxSource, reason: FetchReason) {
  const read = inboxReads[source]
  return resourceCache.fetch<unknown>(read.key, (signal) => {
    if (source === 'schedule_failure') return readAllScheduleFailures(signal)
    if (source === 'goal_confirmation') return readAwaitingGoalsRelay(signal)
    if (source === 'tool_approval') return readToolApprovalWaits(signal)
    return source === 'channel_gate'
      ? apiGet<unknown>(read.path, { signal, bodyFormat: 'text',
          decode: (text) => read.decode(readGatePayload(text)) })
      : apiGet<unknown>(read.path, { signal, decode: read.decode })
  }, { ttlMs: 8_000, topics: read.topics, reason })
}

function isCurrent(observation: Observed<unknown>, problem?: string | null): boolean {
  return observation.kind === 'value' && !observation.stale && problem == null
}

function renderSourceAlert(label: string, observation: Observed<unknown>, problem?: string | null, inset = true) {
  if (observation.kind === 'loading') return null
  const reason = observation.kind === 'failed' ? observation.error.message
    : observation.kind === 'absent' || observation.kind === 'unreported' ? observation.reason : problem
  if (reason || observation.kind !== 'value') {
    return html`<div className=${inset ? 'wk-notice wk-notice--err wk-inset' : 'wk-notice wk-notice--err'} role="alert">${label} 조회 불가${reason ? ` · ${reason}` : ''}</div>`
  }
  return null
}

/** Each source's `late` is `useLateRead` of its observation. */
function renderSourceSyncPill(sources: readonly { label: string; observation: Observed<unknown>; late: boolean; problem?: string | null }[]) {
  const loadingLabels: string[] = []
  const staleLabels: string[] = []
  for (const s of sources) {
    if (s.observation.kind === 'loading') {
      loadingLabels.push(s.label)
    } else if (s.late && s.problem == null) {
      staleLabels.push(s.label)
    }
  }
  const parts: string[] = []
  if (loadingLabels.length > 0) parts.push(`${loadingLabels.join(', ')} 불러오는 중…`)
  if (staleLabels.length > 0) parts.push(`${staleLabels.join(', ')} · 마지막 조회 결과`)
  if (parts.length === 0) return null
  const text = parts.join(' · ')
  const tone = staleLabels.length > 0 ? 'warn' : 'info'
  return html`
    <span className=${`wk-status-pill wk-status-pill--${tone}`} role="status" title=${text}>
      ${loadingLabels.length > 0 && html`<${InlineSpinner} />`}
      <span className="wk-status-pill-text">${text}</span>
    </span>
  `
}

function canDecideInboxSource(_source: InboxSource, session: AuthSession): boolean {
  return canAccessAdmin(session)
}

export function InboxTab(props: WorkspaceViewProps) {
  const epoch = sessionEpoch.value
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canDecideAdmin = canAccessAdmin(session)
  const [pendingAlwaysAllow, setPendingAlwaysAllow] = useState<'workspace' | 'external' | null>(null)
  const availableSources = canReadMember ? allInboxSources : noInboxSources
  const approvalsObs = resourceCache.observe<ToolApprovalWait[]>(inboxReads.tool_approval.key).value
  const asksObs = resourceCache.observe<ReturnType<typeof decodeKeeperAsks>>(inboxReads.keeper_ask.key).value
  const gateObs = resourceCache.observe<ReturnType<typeof decodeGatePayload>>(inboxReads.channel_gate.key).value
  const goalsObs = resourceCache.observe<GoalItem[]>(inboxReads.goal_confirmation.key).value
  const scheduleFailuresObs = resourceCache.observe<ReturnType<typeof decodeScheduleFailures>>(inboxReads.schedule_failure.key).value
  const observations = { tool_approval: approvalsObs, keeper_ask: asksObs, channel_gate: gateObs, goal_confirmation: goalsObs, schedule_failure: scheduleFailuresObs }
  const lateReads = {
    tool_approval: useLateRead(approvalsObs),
    keeper_ask: useLateRead(asksObs),
    channel_gate: useLateRead(gateObs),
    goal_confirmation: useLateRead(goalsObs),
    schedule_failure: useLateRead(scheduleFailuresObs),
  }
  const gate = canReadMember && gateObs.kind === 'value' ? gateObs.data : null
  const approvals = canReadMember && approvalsObs.kind === 'value' ? approvalsObs.data : emptyRows
  const asks = canReadMember && asksObs.kind === 'value' ? asksObs.data : emptyRows
  const gates = gate?.pending ?? emptyRows
  const audit = gate?.resolved ?? emptyRows
  const goals = canReadMember && goalsObs.kind === 'value' ? goalsObs.data : emptyRows
  const scheduleFailures = canReadMember && scheduleFailuresObs.kind === 'value' ? scheduleFailuresObs.data : emptyRows
  const current: Record<InboxSource | 'audit', boolean> = {
    tool_approval: canReadMember && isCurrent(approvalsObs),
    keeper_ask: canReadMember && isCurrent(asksObs),
    channel_gate: canReadMember && isCurrent(gateObs, gate?.queueError),
    goal_confirmation: canReadMember && isCurrent(goalsObs),
    schedule_failure: canReadMember && isCurrent(scheduleFailuresObs),
    audit: canReadMember && isCurrent(gateObs, gate?.auditError),
  }
  const [requestedFilter, setFilter] = useState<InboxFilter>('all')
  const linkedAskId = canReadMember ? props.entityId : undefined
  const linkedKey = linkedAskId ? `ask:${linkedAskId}` : null
  const filter = linkedKey ? 'keeper_ask' : requestedFilter
  const filterCurrent = filter === 'all' ? availableSources.every((source) => current[source]) : current[filter]
  const [listSelection, setSelectedKey] = useState<string | null>(null)
  const selectedKey = linkedKey ?? listSelection
  const [detailVisible, setDetailVisible] = useState(false)
  const leaveLinkedAsk = () => { if (linkedKey) props.onNavigate(ROUTE.workInbox) }

  const [liveRevisionByKey, setLiveRevisionByKey] = useState<Record<string, string | number>>({})
  const liveRevisionRef = useRef(liveRevisionByKey)
  liveRevisionRef.current = liveRevisionByKey

  const [gateRejectReason, setGateRejectReason] = useState('')
  const [gateRememberRule, setGateRememberRule] = useState(false)
  const [askDrafts, setAskDrafts] = useState<Record<string, Record<string, AskAnswerDraft>>>({})
  const [goalRead, setGoalRead] = useState<GoalEvidenceRead | null>(null)
  const [busy, setBusy] = useState(false)
  const [feedback, setFeedback] = useState<{ kind: 'ok' | 'err'; message: string } | null>(null)
  const goalConfAbortRef = useRef<AbortController | null>(null)
  const entryKeysRef = useRef<ReadonlySet<string>>(new Set())
  const rejectedSourceEpoch = useRef(new Map<InboxSource, number>())

  const loadInbox = useCallback(async (reason: FetchReason, sources = availableSources) => {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    const revisionsAtStart = liveRevisionRef.current
    await Promise.all(sources.map(async (source) => {
      const rejected = rejectedSourceEpoch.current
      if (reason === 'sse' && rejected.get(source) === epoch) return
      const result = await refreshInboxSource(source, reason)
      if (!isEpochCurrent(epoch)) return
      if (result.kind === 'failed' && result.error.status === 401) rejected.set(source, epoch)
      if (result.kind === 'value') rejected.delete(source)
      if (reason === 'sse' || source === 'goal_confirmation' || !isCurrent(result)) return
      if (source === 'channel_gate' && result.kind === 'value'
        && isRecord(result.data) && result.data.queueError !== null) return

      // An explicit successful read may unlock just its own rows.
      // Drift observed while that read was in flight still requires review.
      setLiveRevisionByKey((previous) => {
        const next = { ...previous }
        let changed = false
        for (const key of Object.keys(previous)) {
          if (!key.startsWith(`${keyPrefixBySource[source]}:`) || previous[key] !== revisionsAtStart[key]) continue
          delete next[key]
          changed = true
        }
        return changed ? next : previous
      })
    }))
  }, [availableSources, epoch])

  useEffect(() => {
    setLiveRevisionByKey({})
    setBusy(false)
    setFeedback(null)
    setAskDrafts({})
    setSelectedKey(null)
    void loadInbox('mount')
  }, [loadInbox])
  useEffect(() => {
    if (filterCurrent) markViewSynced()
  }, [filter, filterCurrent, approvalsObs, asksObs, gateObs, goalsObs])

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    const pending = new Set<InboxSource>()
    const queueRefresh = (sources: readonly InboxSource[]) => {
      for (const source of sources) pending.add(source)
      if (timer !== null || pending.size === 0) return
      timer = setTimeout(() => {
        timer = null
        const sources = [...pending]
        pending.clear()
        void loadInbox('sse', sources)
      }, 450)
    }
    const invalidateSources = () => {
      if (!isEpochCurrent(epoch)) return
      for (const source of availableSources) resourceCache.invalidateKey(inboxReads[source].key)
    }
    const unsub = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const topics = extractObserverTopics(frame)
      const sources = availableSources.filter((source) => topics.some((topic) => inboxReads[source].topics.includes(topic)))
      const data = isRecord(frame.data) ? frame.data : null
      const payload = isRecord(data?.payload) ? data.payload : data
      if (payload !== null) {
        const revision = asNonEmptyString(payload.revision)
          ?? asSafeInt(payload.sequence)
          ?? asNonEmptyString(payload.criterion_revision)
          ?? `sse-${Date.now()}`
        const drift: Record<string, string | number> = {}
        for (const source of sources) {
          const targetId = inboxEventTarget(source, payload)
          if (targetId === null) continue
          const key = `${keyPrefixBySource[source]}:${targetId}`
          if (entryKeysRef.current.has(key)) drift[key] = revision
        }
        if (Object.keys(drift).length > 0) setLiveRevisionByKey((prev) => ({ ...prev, ...drift }))
      }
      queueRefresh(sources)
    })
    const unsubResync = subscribeObserverResync((reason) => {
      invalidateSources()
      if (reason === 'observer_resync_required') queueRefresh(availableSources)
    })
    const unsubReconnect = subscribeObserverReconnect(() => queueRefresh(availableSources))
    return () => {
      unsub()
      unsubResync()
      unsubReconnect()
      if (timer !== null) clearTimeout(timer)
    }
  }, [availableSources, epoch, loadInbox])

  const gateReadAtMs = gateObs.kind === 'value' ? gateObs.updatedAt : null
  const entries = useMemo<readonly InboxEntry[]>(() => {
    const list: InboxEntry[] = []
    for (const item of approvals) {
      list.push({ kind: 'tool_approval', key: `tool:${item.approvalId}`, waitingSinceMs: waitingSinceAskedAt(item.askedAt), item })
    }
    for (const item of asks) {
      list.push({ kind: 'keeper_ask', key: `ask:${item.askId}`, waitingSinceMs: waitingSinceAskedAt(item.askedAt), item })
    }
    for (const item of gates) {
      list.push({ kind: 'channel_gate', key: `gate:${item.id}`, waitingSinceMs: waitingSinceGateRead(item, gateReadAtMs), item })
    }
    for (const goal of goals) {
      list.push({ kind: 'goal_confirmation', key: `goal:${goal.id}`, waitingSinceMs: null, goal })
    }
    for (const item of scheduleFailures) {
      list.push({
        kind: 'schedule_failure', key: `schedule:${item.scheduleId}`,
        waitingSinceMs: item.failedAt === null ? null : Date.parse(item.failedAt), item,
      })
    }
    return orderByWait(list)
  }, [approvals, asks, gates, goals, scheduleFailures, gateReadAtMs])
  entryKeysRef.current = useMemo(() => new Set(entries.map((e) => e.key)), [entries])

  const filteredEntries = useMemo(() => {
    if (filter === 'all') return entries
    if (filter === 'audit') return []
    return entries.filter((e) => e.kind === filter)
  }, [entries, filter])

  useEffect(() => {
    // The linked Ask supplies its own selection until the reader returns to the list.
    if (linkedKey === null && filter !== 'audit') {
      setSelectedKey((prev) => {
        if (prev && filteredEntries.some((e) => e.key === prev)) return prev
        return filteredEntries[0]?.key ?? null
      })
    }
  }, [filter, filteredEntries, linkedKey])

  const selectedEntry = useMemo(
    () => filteredEntries.find((e) => e.key === selectedKey) ?? null,
    [filteredEntries, selectedKey],
  )
  const askOnScreen = detailVisible && selectedEntry?.kind === 'keeper_ask' ? selectedEntry.item.askId : null
  useEffect(() => {
    if (askOnScreen === null) return
    const owner = { askId: askOnScreen, epoch }
    visibleInboxAsk.value = owner
    return () => { if (visibleInboxAsk.peek() === owner) visibleInboxAsk.value = null }
  }, [askOnScreen, epoch])
  const linkedAskAbsent = Boolean(linkedAskId && current.keeper_ask && !selectedEntry)
  const askHeading = useRef<HTMLHeadingElement>(null)
  const pendingFocus = useRef<{ askId: string; from: Element | null } | null>(null)

  // Only a new address asks for focus. While its row is loading, the reader
  // can keep using the rest of the dashboard without being pulled back.
  useLayoutEffect(() => {
    if (!linkedAskId) return
    pendingFocus.current = { askId: linkedAskId, from: document.activeElement }
    const cancel = () => { pendingFocus.current = null }
    document.addEventListener('pointerdown', cancel, true)
    document.addEventListener('keydown', cancel, true)
    return () => {
      cancel()
      document.removeEventListener('pointerdown', cancel, true)
      document.removeEventListener('keydown', cancel, true)
    }
  }, [linkedAskId, epoch])

  useLayoutEffect(() => {
    const request = pendingFocus.current
    if (!request || request.askId !== linkedAskId) return
    if (linkedAskAbsent) {
      pendingFocus.current = null
      return
    }
    const heading = askHeading.current
    if (!heading || askOnScreen !== linkedAskId) return
    pendingFocus.current = null
    const active = document.activeElement
    if (active === request.from || active === document.body || active === heading.closest('.md-detail')) {
      heading.focus({ preventScroll: true })
    }
  }, [linkedAskId, askOnScreen, linkedAskAbsent, epoch])
  const isToolApprovalSelected = selectedEntry?.kind === 'tool_approval'
  const [countdownNowMs, setCountdownNowMs] = useState(() => Date.now())
  useEffect(() => {
    if (!isToolApprovalSelected) return undefined
    setCountdownNowMs(Date.now())
    const timer = setInterval(() => setCountdownNowMs(Date.now()), 1000)
    return () => clearInterval(timer)
  }, [isToolApprovalSelected])
  const selectedGoal = selectedEntry?.kind === 'goal_confirmation' ? selectedEntry.goal : null
  const selectedGoalRead = goalRead?.epoch === epoch && goalRead.goalId === selectedGoal?.id
    ? goalRead : null
  const goalConfEvidence = selectedGoalRead?.evidence ?? null
  const goalConfCurrent = selectedGoalRead?.kind === 'value'
    && selectedGoalRead.planning === goalsObs && isCurrent(goalsObs)

  const loadGoalConf = useCallback(async (goalId: string, planning: Observed<readonly GoalItem[]>, explicit = false) => {
    if (!canAccessAdmin(authSession.peek()) || !isEpochCurrent(epoch) || !isCurrent(planning)) return
    goalConfAbortRef.current?.abort()
    const controller = new AbortController()
    goalConfAbortRef.current = controller
    const signal = controller.signal
    const owner = { epoch, goalId, planning }
    const key = `goal:${goalId}`
    const revisionAtStart = liveRevisionRef.current[key]
    const retainEvidence = (previous: GoalEvidenceRead | null): GoalConfirmationEvidence | null =>
      previous?.epoch === epoch && previous.goalId === goalId ? previous.evidence : null
    const isTransientFailure = (kind: string): boolean =>
      kind === 'network' || kind === 'timeout' || kind === 'server'

    setGoalRead((previous) => ({ ...owner, kind: 'loading', evidence: retainEvidence(previous) }))
    const wsRes = await readWorkspacePrecondition(undefined, { requireRuntimeInstanceId: true })
    if (signal.aborted || !isEpochCurrent(epoch)) return
    if (!wsRes.ok) {
      const keep = isTransientFailure(wsRes.error.kind)
      setGoalRead((previous) => ({
        ...owner,
        kind: 'failed',
        reason: wsRes.error.message,
        evidence: keep ? retainEvidence(previous) : null,
      }))
      return
    }
    const params = new URLSearchParams({
      goal_id: goalId,
      expected_base_path: wsRes.value.base_path,
      expected_masc_root: wsRes.value.masc_root,
    })
    const res = await apiGet<unknown>(`/api/v1/goals/confirmation?${params.toString()}`, { signal })
    if (signal.aborted || !isEpochCurrent(epoch)) return
    if (!res.ok) {
      const keep = isTransientFailure(res.error.kind)
      setGoalRead((previous) => ({
        ...owner,
        kind: 'failed',
        reason: res.error.message,
        evidence: keep ? retainEvidence(previous) : null,
      }))
      return
    }
    const decoded = decodeGoalConfirmation(res.value, goalId, wsRes.value)
    if (!decoded.ok) {
      setGoalRead({
        ...owner,
        kind: 'failed',
        reason: decoded.error,
        evidence: null,
      })
      return
    }
    setGoalRead({ ...owner, kind: 'value', evidence: decoded.value })
    if (explicit && resourceCache.peek(inboxReads.goal_confirmation.key) === planning) {
      setLiveRevisionByKey((previous) => {
        if (previous[key] === undefined || previous[key] !== revisionAtStart) return previous
        const next = { ...previous }
        delete next[key]
        return next
      })
    }
  }, [epoch, canDecideAdmin])

  useEffect(() => {
    setGateRejectReason('')
    setGateRememberRule(false)
  }, [selectedKey])

  useEffect(() => {
    if (!selectedGoal?.id || filter === 'audit' || !canDecideAdmin || !isCurrent(goalsObs)) return undefined
    void loadGoalConf(selectedGoal.id, goalsObs)
    return () => goalConfAbortRef.current?.abort()
  }, [selectedGoal?.id, goalsObs, filter === 'audit', loadGoalConf, canDecideAdmin])

  const canDecide = (source: InboxSource) => {
    const cur = authSession.peek()
    if (!canDecideInboxSource(source, cur)) return false
    if (busy || !isEpochCurrent(epoch)) return false
    const observation = resourceCache.peek(inboxReads[source].key)
    if (!observation || !isCurrent(observation)) return false
    return source !== 'channel_gate'
      || (observation.kind === 'value' && isRecord(observation.data) && observation.data.queueError === null)
  }

  const handleToolApproval = async (item: ToolApprovalWait, decision: 'approve' | 'deny') => {
    if (!canDecide('tool_approval')) return
    setBusy(true)
    setFeedback(null)
    const res = await apiMutate<unknown>('POST', '/api/v1/keepers/tool-approval', {
      name: item.keeper,
      tool_call_id: item.toolCallId,
      approval_id: item.approvalId,
      decision,
    })
    if (!isEpochCurrent(epoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `도구 승인 처리 실패: ${res.error.message}` })
      return
    }
    const receipt = isRecord(res.value) ? res.value : null
    const label = `${item.keeper} / ${item.tool}`
    if (receipt?.settled === true) {
      setFeedback({ kind: 'ok', message: `${label} → ${decision === 'approve' ? '승인됨' : '거부됨'}` })
    } else if (receipt?.remembered === true) {
      setFeedback({ kind: 'ok', message: `${label} · 같은 호출이 재시도될 때 적용할 결정으로 저장했습니다.` })
    } else {
      setFeedback({ kind: 'err', message: `${label} · 결정 접수를 확인하지 못했습니다.` })
    }
    resourceCache.invalidateTopic('tool_approval')
    await loadInbox('manual', ['tool_approval'])
    void refreshPendingHitl()
  }

  const handleGateResolve = async (item: GatePendingItem, decision: 'approve' | 'reject') => {
    if (!canDecide('channel_gate')) return
    if (decision === 'reject' && !gateRejectReason.trim()) {
      setFeedback({ kind: 'err', message: 'Gate 거절(reject) 시 사유를 입력하세요.' })
      return
    }
    setBusy(true)
    setFeedback(null)
    const body: Record<string, unknown> = {
      id: item.id,
      decision,
      remember_rule: decision === 'approve' ? gateRememberRule : false,
    }
    if (decision === 'reject') body.reason = gateRejectReason.trim()
    const res = await apiMutate<unknown>('POST', '/api/v1/dashboard/gate/resolve', body)
    if (!isEpochCurrent(epoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `Gate 결정 실패: ${res.error.message}` })
      return
    }
    setGateRejectReason('')
    setGateRememberRule(false)
    const receipts = isRecord(res.value) && Array.isArray(res.value.audit_receipts)
      ? res.value.audit_receipts
      : []
    const auditFailed = receipts.some((r) => isRecord(r) && r.recorded === false)
    setFeedback({
      kind: auditFailed ? 'err' : 'ok',
      message: auditFailed
        ? `Gate ${item.id} (${item.toolName}) → ${gateDecisionLabel(decision)}됨 · 감사 기록 저장 실패`
        : `Gate ${item.id} (${item.toolName}) → ${gateDecisionLabel(decision)}됨`,
    })
    resourceCache.invalidateTopic('gate')
    await loadInbox('manual', ['channel_gate'])
    void refreshPendingHitl()
  }

  const handleGateRetryAutoJudge = async (item: GatePendingItem) => {
    if (!canDecide('channel_gate')) return
    if (!isBlockedDisposition(item.disposition) || !item.inputHash || !item.exactAttempt) return
    setBusy(true)
    setFeedback(null)
    try {
      await retryGateAutoJudge(item.id, {
        input_hash: item.inputHash,
        sequence: item.sequence,
        exact_attempt: item.exactAttempt,
        summary_attempt_disposition: item.disposition,
      })
      if (!isEpochCurrent(epoch)) return
      setFeedback({ kind: 'ok', message: `Gate ${item.id} Auto-Judge 재시도를 요청했습니다.` })
      resourceCache.invalidateTopic('gate')
      await loadInbox('manual', ['channel_gate'])
    } catch (err) {
      if (!isEpochCurrent(epoch)) return
      setFeedback({
        kind: 'err',
        message: `Auto-Judge 재시도 실패: ${err instanceof Error ? err.message : String(err)}`,
      })
    } finally {
      if (isEpochCurrent(epoch)) setBusy(false)
    }
  }

  const handleDeleteApprovalRule = async (rule: KeeperApprovalRule) => {
    if (!canAccessAdmin(authSession.peek()) || busy || !isEpochCurrent(epoch)) return
    setBusy(true)
    setFeedback(null)
    try {
      const res = await deleteGateApprovalRule(rule.id)
      if (!isEpochCurrent(epoch)) return
      const auditFailed = res.audit.recorded === false
      setFeedback({
        kind: auditFailed ? 'err' : 'ok',
        message: auditFailed
          ? `승인 규칙 ${rule.id} (${rule.tool_name}) 삭제됨 · 감사 기록 저장 실패`
          : `승인 규칙 ${rule.id} (${rule.tool_name}) 삭제됨`,
      })
      resourceCache.invalidateTopic('gate')
      await loadInbox('manual', ['channel_gate'])
    } catch (err) {
      if (!isEpochCurrent(epoch)) return
      setFeedback({
        kind: 'err',
        message: `승인 규칙 삭제 실패: ${err instanceof Error ? err.message : String(err)}`,
      })
    } finally {
      if (isEpochCurrent(epoch)) setBusy(false)
    }
  }

  const handleSetGateMode = async (
    scope: 'workspace' | 'external',
    nextMode: GateMode,
    prevMode: GateMode,
    selectEl?: HTMLSelectElement,
  ) => {
    if (!canAccessAdmin(authSession.peek()) || busy || !isEpochCurrent(epoch)) {
      if (selectEl) selectEl.value = prevMode
      return
    }
    setPendingAlwaysAllow(null)
    setBusy(true)
    setFeedback(null)
    try {
      const res = scope === 'workspace'
        ? await setGateMode(nextMode)
        : await setExternalGateMode(nextMode)
      if (!isEpochCurrent(epoch)) return
      const label = scope === 'workspace' ? '워크스페이스' : '외부 서비스'
      if (res.recovery_status === 'failed' || res.recovery_status === 'partial') {
        const detail = res.recovery_error ? ` (${res.recovery_error})` : ''
        setFeedback({
          kind: 'err',
          message: `${label} Gate 모드: ${gateModeLabel(nextMode)} · 대기 건 복구 ${res.recovery_status}${detail}`,
        })
      } else {
        setFeedback({
          kind: 'ok',
          message: `${label} Gate 모드: ${gateModeLabel(nextMode)}`,
        })
      }
      resourceCache.invalidateTopic('gate')
      await loadInbox('manual', ['channel_gate'])
    } catch (err) {
      if (selectEl) selectEl.value = prevMode
      if (!isEpochCurrent(epoch)) return
      setFeedback({
        kind: 'err',
        message: `Gate 모드 변경 실패: ${err instanceof Error ? err.message : String(err)}`,
      })
    } finally {
      if (isEpochCurrent(epoch)) setBusy(false)
    }
  }

  const clearAskDraft = (askId: string) => {
    setAskDrafts((prev) => {
      if (!(askId in prev)) return prev
      const next = { ...prev }
      delete next[askId]
      return next
    })
  }

  const handleAnswerAsk = async (ask: KeeperAskItem) => {
    if (!canDecide('keeper_ask')) return
    const draft = askDrafts[ask.askId] ?? {}
    const missing = ask.questions.filter((q) => {
      const resp = draft[q.questionId]
      if (!resp) return true
      if (resp.kind === 'wrote') return resp.text.trim() === ''
      if (resp.kind === 'chose') return resp.choiceIds.length === 0
      return false
    })
    if (missing.length > 0) {
      setFeedback({ kind: 'err', message: `미응답 질문이 ${missing.length}개 있습니다.` })
      return
    }
    const answers = ask.questions.map((q) => {
      const resp = draft[q.questionId]!
      if (resp.kind === 'chose') {
        return { question_id: q.questionId, response: { kind: 'chose', choice_ids: resp.choiceIds } }
      }
      if (resp.kind === 'wrote') {
        return { question_id: q.questionId, response: { kind: 'wrote', text: resp.text.trim() } }
      }
      return { question_id: q.questionId, response: { kind: 'skipped' } }
    })
    setBusy(true)
    setFeedback(null)
    const res = await apiMutate<unknown>('POST', '/api/v1/keepers/ask-answer', {
      name: ask.keeper,
      ask_id: ask.askId,
      answers,
    })
    if (!isEpochCurrent(epoch)) return
    setBusy(false)
    const unconfirmedMessage = '답변 기록 여부를 확인할 수 없습니다. 질문 상태를 다시 확인합니다.'
    if (res.ok) {
      if (readAskAnswerRecorded(res.value, ask.askId) === true) {
        clearAskDraft(ask.askId)
        setFeedback({ kind: 'ok', message: `${ask.keeper} 질문(${ask.askId})에 답변을 기록했습니다.` })
      } else {
        setFeedback({ kind: 'err', message: unconfirmedMessage })
      }
    } else {
      switch (decodeAskAnswerRefusal(res.error.status, res.error.body, ask.askId)) {
        case 'keeper_shutting_down':
          setFeedback({
            kind: 'err',
            message: `${ask.keeper}가 종료 중이라 답변을 기록하지 않았습니다. Keeper가 다시 켜진 뒤 보내 주세요.`,
          })
          return
        case 'answered':
          clearAskDraft(ask.askId)
          setFeedback({ kind: 'err', message: '이미 답변이 기록된 질문입니다.' })
          break
        case 'withdrawn':
          clearAskDraft(ask.askId)
          setFeedback({ kind: 'err', message: '철회된 질문입니다.' })
          break
        case 'recording_unconfirmed':
          setFeedback({ kind: 'err', message: unconfirmedMessage })
          break
        case null: {
          const { kind, status, body } = res.error
          const unconfirmedServerFailure = status !== null && status >= 500
            && readAskAnswerRecorded(body, ask.askId) !== false
          if (kind === 'decode' || kind === 'network' || kind === 'timeout'
            || kind === 'aborted' || unconfirmedServerFailure) {
            setFeedback({ kind: 'err', message: unconfirmedMessage })
            break
          }
          if (kind === 'conflict_cas' || status === 409) {
            setFeedback({ kind: 'err', message: '질문 상태를 다시 확인합니다.' })
            break
          }
          setFeedback({ kind: 'err', message: `Ask 답변 제출 실패: ${res.error.message}` })
          return
        }
      }
    }
    resourceCache.invalidateTopic('ask')
    await loadInbox('manual', ['keeper_ask'])
    void refreshPendingHitl()
  }

  const handleConfirmGoal = async (ev: GoalConfirmationEvidence) => {
    if (!canDecide('goal_confirmation') || selectedGoalRead?.kind !== 'value'
      || resourceCache.peek(inboxReads.goal_confirmation.key) !== selectedGoalRead.planning) return
    setBusy(true)
    setFeedback(null)
    const res = await apiMutate<unknown>('POST', '/api/v1/goals/confirmation', {
      goal_id: ev.goalId,
      criterion_revision: ev.criterionRevision,
      request_id: ev.requestId,
      verification_run_id: ev.verificationRunId,
      expected_workspace: ev.workspace,
      expected_operator_id: ev.inspectionOperatorId,
      expected_runtime_instance_id: ev.runtimeInstanceId,
    })
    if (!isEpochCurrent(epoch)) return
    setBusy(false)
    if (!res.ok) {
      setFeedback({ kind: 'err', message: `목표 완료 확정 실패: ${res.error.message}` })
      return
    }
    setFeedback({ kind: 'ok', message: `목표 ${ev.goalId} 완료 확정됨` })
    resourceCache.invalidateTopic('goals')
    await loadInbox('manual', ['goal_confirmation'])
    void refreshPendingHitl()
  }

  const setQuestionDraft = (askId: string, questionId: string, next: AskAnswerDraft | null) => {
    setAskDrafts((prev) => {
      const currentAsk = { ...(prev[askId] ?? {}) }
      if (next === null) {
        delete currentAsk[questionId]
      } else {
        currentAsk[questionId] = next
      }
      return { ...prev, [askId]: currentAsk }
    })
  }

  const auditColumns = useMemo<readonly DataTableColumn<GateResolvedAuditRow>[]>(() => [
    {
      id: 'resolvedAt',
      header: '시각',
      accessor: (r) => formatRelativeTime(r.resolvedAt),
      sortValue: (r) => r.resolvedAt,
      sortable: true,
    },
    { id: 'keeper', header: 'Keeper', cell: (r) => html`<${KeeperBadge} id=${r.keeper} size="sm" />` },
    { id: 'tool', header: 'Tool', accessor: (r) => r.toolName },
    {
      id: 'decision',
      header: '판정',
      cell: (r) => html`
        <span className=${`wk-badge ${r.decision === 'approve' ? 'wk-badge--ok' : 'wk-badge--err'}`}>
          ${gateDecisionLabel(r.decision)}
        </span>
      `,
    },
    {
      id: 'source',
      header: '출처',
      cell: (r) => {
        const badge = decisionSourceBadge(r.decisionSource)
        return badge
          ? html`<span className=${`wk-badge ${badge.tone}`}>${badge.label}</span>`
          : '판단 주체 미확인'
      },
    },
    { id: 'actor', header: '처리자', accessor: (r) => r.actor },
    { id: 'reason', header: '사유', accessor: (r) => r.reason },
  ], [])

  const wsId = activeWorkspaceId.value
  const selectedCanDecide = selectedEntry === null
    ? canDecideAdmin
    : canDecideInboxSource(selectedEntry.kind, session)
  const actionDisabled = !selectedCanDecide || busy || (selectedEntry !== null && !current[selectedEntry.kind])
  const refreshVisibleSources = () => {
    if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()
    if (filter === 'all') return loadInbox('manual')
    return loadInbox('manual', [filter === 'audit' ? 'channel_gate' : filter])
  }
  const chips: readonly { id: InboxFilter; label: string; count: number; ready: boolean }[] = [
    { id: 'all', label: 'All Open', count: entries.length, ready: availableSources.every((source) => current[source]) },
    { id: 'tool_approval', label: 'Tool Approvals', count: approvals.length, ready: current.tool_approval },
    { id: 'keeper_ask', label: 'Keeper Asks', count: asks.length, ready: current.keeper_ask },
    { id: 'channel_gate', label: 'Channel Gate', count: gates.length, ready: current.channel_gate },
    { id: 'goal_confirmation', label: 'Goal Confirm', count: goals.length, ready: current.goal_confirmation },
    { id: 'schedule_failure', label: 'Schedule Failures', count: scheduleFailures.length, ready: current.schedule_failure },
    { id: 'audit', label: '24h Decisions', count: audit.length, ready: current.audit && !gate?.auditPartial },
  ]
  const decisionPill = busy
    ? html`<span className="wk-status-pill wk-status-pill--info" role="status" title="결정 응답을 기다리는 중…"><${InlineSpinner} /><span className="wk-status-pill-text">결정 응답을 기다리는 중…</span></span>`
    : feedback?.kind === 'ok'
      ? html`<span className="wk-status-pill wk-status-pill--ok" role="status" title=${feedback.message}><span className="wk-status-pill-text">${feedback.message}</span></span>`
      : null
  const decisionErrorNotice = !busy && feedback?.kind === 'err'
    ? html`<div className="wk-notice wk-notice--err" role="alert">${feedback.message}</div>`
    : null

  const chipsBar = html`
    <div className="wk-toolbar">
      <div className="wk-chips" role="group" aria-label="인박스 필터">
        ${chips.map((chip) => html`
          <button key=${chip.id} type="button" className="wk-chip" aria-pressed=${filter === chip.id} onClick=${() => { leaveLinkedAsk(); setFilter(chip.id) }}>
            ${chip.label} <span className="wk-chip-count">${chip.ready ? chip.count : '—'}</span>
          </button>
        `)}
      </div>
      <div className="wk-toolbar-end">
        ${decisionPill}
        <${RefreshButton} onRefresh=${refreshVisibleSources} />
      </div>
    </div>
  `

  const accessNotice = !canReadMember
    ? html`<div className="wk-notice wk-notice--info" data-testid="inbox-member-locked" role="status">워크스페이스 구성원(Admin/Worker)만 HITL Inbox를 조회할 수 있습니다.</div>`
    : !canDecideAdmin
      ? html`<div className="wk-notice wk-notice--info" data-testid="inbox-admin-locked" role="status">HITL 승인·거절·답변·확정 결정은 관리자 전용입니다.</div>`
      : null

  if (filter === 'audit') {
    const auditSyncPill = renderSourceSyncPill([
      { label: 'Channel Gate 결정 이력', observation: gateObs, late: lateReads.channel_gate, problem: gate?.auditError },
    ])
    return html`
      <div className="wk-scroll-body">
        ${chipsBar}
        ${decisionErrorNotice}
        <div className="wk-pane-head">
          <h2 className="wk-pane-title">24h Decisions <span className="wk-chip-count">(${current.audit && !gate?.auditPartial ? audit.length : '—'})</span></h2>
          <div className="wk-pane-status-slot" data-testid="inbox-audit-sync-slot">
            ${auditSyncPill}
          </div>
        </div>
        ${renderSourceAlert('Channel Gate 결정 이력', gateObs, gate?.auditError, false)}
        ${gate?.auditPartial && html`
          <div className="wk-notice wk-notice--warn" role="note">조회 범위 제한으로 최근 24시간의 결정 이력이 일부만 표시됩니다.</div>
        `}
        ${(current.audit || audit.length > 0) && html`
          <${DataTable}
            data=${audit}
            columns=${auditColumns}
            initialSort=${{ id: 'resolvedAt', desc: true }}
            getRowId=${(r: GateResolvedAuditRow) => `${r.id}-${r.resolvedAt}`}
            caption="최근 24시간 HITL 결정 감사 로그"
            emptyLabel=${gate?.auditPartial ? '조회된 범위에 결정 기록이 없습니다.' : '최근 24시간 내 처리된 결정 기록이 없습니다.'}
          />
        `}
      </div>
    `
  }

  const shownSources = filter === 'all' ? availableSources : [filter]
  const queueSyncPill = renderSourceSyncPill(
    shownSources.map((source) => ({
      label: inboxReads[source].label,
      observation: observations[source],
      late: lateReads[source],
      problem: source === 'channel_gate' ? gate?.queueError : null,
    })),
  )
  const masterPane = html`
    <div className="wk-pane-col">
      <div className="wk-pane-head">
        <h2 className="wk-pane-title">Unified HITL Queue
          <span className="wk-chip-count">(${filterCurrent ? filteredEntries.length : '—'})</span>
        </h2>
        <div className="wk-pane-status-slot" data-testid="inbox-queue-sync-slot">
          ${queueSyncPill}
        </div>
      </div>
      ${shownSources.map((source) => html`<${Fragment} key=${source}>${renderSourceAlert(inboxReads[source].label,
        observations[source], source === 'channel_gate' ? gate?.queueError : null)}<//>`)}
      <${VirtualList}
        items=${filteredEntries}
        estimateSize=${76}
        height="100%"
        ariaLabel="통합 HITL 대기열"
        keyboardNavigation=${true}
        getItemKey=${(e: InboxEntry) => e.key}
        empty=${filterCurrent
          ? html`<div className="wk-detail-pad"><span className="dtable-absent">처리가 필요한 항목이 없습니다.</span></div>`
          : null}
        renderItem=${(entry: InboxEntry) => {
          const badgeLabel = entry.kind === 'tool_approval'
            ? 'Tool Approval'
            : entry.kind === 'keeper_ask'
              ? 'Keeper Ask'
              : entry.kind === 'channel_gate'
                ? 'Channel Gate'
                : entry.kind === 'goal_confirmation'
                  ? 'Goal Confirm'
                  : 'Schedule Failure'
          const title = entry.kind === 'tool_approval'
            ? `${entry.item.tool} — ${entry.item.question || '도구 실행 승인'}`
            : entry.kind === 'keeper_ask'
              ? entry.item.questions[0]?.header ?? entry.item.askId
              : entry.kind === 'channel_gate'
                ? `${entry.item.toolName} · ${gatePhaseLabel(entry.item.phase)}`
                : entry.kind === 'goal_confirmation'
                  ? entry.goal.title
                  : `${entry.item.scheduleId} — ${entry.item.error}`
          const keeper = entry.kind === 'tool_approval'
            ? entry.item.keeper
            : entry.kind === 'keeper_ask'
              ? entry.item.keeper
              : entry.kind === 'channel_gate'
                ? entry.item.keeper
                : entry.kind === 'goal_confirmation'
                  ? 'verifier'
                  : 'schedule_runner'
          return html`
            <button
              type="button"
              className="wk-row-btn"
              data-selected=${selectedKey === entry.key ? 'true' : 'false'}
              onClick=${() => {
                if (linkedKey && entry.kind === 'keeper_ask') {
                  props.onNavigate(entityPath(ROUTE.workInbox, entry.item.askId))
                } else {
                  setSelectedKey(entry.key)
                }
              }}
            >
              <div className="wk-row-top">
                <span className="wk-row-title">${title}</span>
                <span className=${`wk-badge ${entry.kind === 'schedule_failure' ? 'wk-badge--err' : 'wk-badge--warn'}`}>${badgeLabel}</span>
              </div>
              <div className="wk-row-meta">
                <${KeeperBadge} id=${keeper} size="sm" />
                ${liveRevisionByKey[entry.key] !== undefined && html`<span className="wk-badge wk-badge--err">SSE 변경 감지됨</span>`}
                <${QueueWait} entry=${entry} />
              </div>
            </button>
          `
        }}
      />
    </div>
  `

  const detailPane = selectedEntry
    ? html`
        <div className="wk-detail-pad">
          ${decisionErrorNotice}
          ${selectedEntry.kind === 'tool_approval' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--warn">Tool Approval</span>
                <h2 className="wk-heading">${selectedEntry.item.tool}</h2>
              </div>
              <${KeeperBadge} id=${selectedEntry.item.keeper} portrait=${true} />
            </div>
            ${selectedEntry.item.question && html`<${MarkdownContent} class="wk-prose" text=${selectedEntry.item.question} />`}
            ${selectedEntry.item.because && html`
              <div className="wk-notice">
                <strong>정책 사유</strong>
                <${MarkdownContent} text=${selectedEntry.item.because} />
              </div>
            `}
            <div className="wk-kv-grid">
              <div className="wk-kv">
                <span className="wk-kv-k">응답 기한</span>
                <span className="wk-kv-v tnum">${toolApprovalTimeoutText(selectedEntry.item, countdownNowMs)}</span>
              </div>
            </div>
            <${ApprovalInputPreview} key=${selectedEntry.key}
              source=${selectedEntry.item.argsPreview}
              label="도구 인자"
              testId="inbox-tool-args"
            />
            <${TargetLockedAction}
              target=${{
                workspaceId: wsId,
                keeper: selectedEntry.item.keeper,
                requestId: selectedEntry.item.approvalId,
                revision: selectedEntry.item.revision,
              }}
              currentRevision=${liveRevisionByKey[selectedEntry.key] ?? selectedEntry.item.revision}
              lockedEpoch=${epoch}
              onRefresh=${() => void loadInbox('manual', ['tool_approval'])}
            >
              <button type="button" className="wk-btn-ok" disabled=${actionDisabled} onClick=${() => void handleToolApproval(selectedEntry.item, 'approve')}>
                승인 (Approve)
              </button>
              <button type="button" className="wk-btn-danger" disabled=${actionDisabled} onClick=${() => void handleToolApproval(selectedEntry.item, 'deny')}>
                거부 (Deny)
              </button>
            <//>
          `}

          ${selectedEntry.kind === 'keeper_ask' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--info">Keeper Ask</span>
                <h2 ref=${askHeading} tabIndex=${-1} className="wk-heading" title=${selectedEntry.item.askId}>
                  ${selectedEntry.item.questions[0]?.header || '질문 응답'}
                </h2>
              </div>
              <${KeeperBadge} id=${selectedEntry.item.keeper} portrait=${true} />
            </div>
            ${selectedEntry.item.context && html`<${MarkdownContent} class="wk-notice" text=${selectedEntry.item.context} />`}
            ${selectedEntry.item.questions.map((q) => {
              const cur = askDrafts[selectedEntry.item.askId]?.[q.questionId]
              const chosenIds = cur?.kind === 'chose' ? cur.choiceIds : []
              const wroteText = cur?.kind === 'wrote' ? cur.text : ''
              return html`
                <section key=${q.questionId} className="wk-section">
                  <div className="wk-section-head">
                    <strong>${q.header}</strong>
                    <span className="wk-badge">${q.mode === 'multi' ? '복수 선택' : '단일 선택'}</span>
                  </div>
                  <${MarkdownContent} class="wk-prose" text=${q.prompt} />
                  ${q.choices.length > 0 && (() => {
                    const hasDescriptions = q.choices.some((c) => Boolean(c.description))
                    const toggleChoice = (choiceId: string, active: boolean) => {
                      const nextIds = q.mode === 'single'
                        ? (active ? [] : [choiceId])
                        : active
                          ? chosenIds.filter((id) => id !== choiceId)
                          : [...chosenIds, choiceId]
                      setQuestionDraft(
                        selectedEntry.item.askId,
                        q.questionId,
                        nextIds.length === 0 ? null : { kind: 'chose', choiceIds: nextIds },
                      )
                    }
                    return hasDescriptions
                      ? html`
                          <div className="wk-ask-choices">
                            ${q.choices.map((c) => {
                              const active = chosenIds.includes(c.choiceId)
                              return html`
                                <div key=${c.choiceId} className="wk-ask-choice-card" data-selected=${active ? 'true' : 'false'}>
                                  <button
                                    type="button"
                                    className="wk-chip"
                                    aria-pressed=${active}
                                    onClick=${() => toggleChoice(c.choiceId, active)}
                                  >
                                    ${c.label}
                                  </button>
                                  ${c.description && html`<${MarkdownContent} class="wk-prose" text=${c.description} />`}
                                </div>
                              `
                            })}
                          </div>
                        `
                      : html`
                          <div className="wk-chips">
                            ${q.choices.map((c) => {
                              const active = chosenIds.includes(c.choiceId)
                              return html`
                                <button
                                  key=${c.choiceId}
                                  type="button"
                                  className="wk-chip"
                                  aria-pressed=${active}
                                  onClick=${() => toggleChoice(c.choiceId, active)}
                                >
                                  ${c.label}
                                </button>
                              `
                            })}
                          </div>
                        `
                  })()}
                  <div className="wk-field">
                    <label htmlFor=${`ask-text-${q.questionId}`}>직접 입력 ${q.freeTextHint ? `(${q.freeTextHint})` : '(선택)'}</label>
                    <input
                      id=${`ask-text-${q.questionId}`}
                      type="text"
                      className="wk-input"
                      value=${wroteText}
                      onInput=${(e: SyntheticEvent) => {
                        const val = (e.target as HTMLInputElement).value
                        setQuestionDraft(
                          selectedEntry.item.askId,
                          q.questionId,
                          val === '' ? null : { kind: 'wrote', text: val },
                        )
                      }}
                    />
                  </div>
                  <div>
                    <button
                      type="button"
                      className="btn-ghost"
                      aria-pressed=${cur?.kind === 'skipped'}
                      onClick=${() => setQuestionDraft(
                        selectedEntry.item.askId,
                        q.questionId,
                        cur?.kind === 'skipped' ? null : { kind: 'skipped' },
                      )}
                    >
                      ${cur?.kind === 'skipped' ? '건너뛰기 선택됨' : '이 질문 건너뛰기'}
                    </button>
                  </div>
                </section>
              `
            })}
            <${TargetLockedAction}
              target=${{
                workspaceId: wsId,
                keeper: selectedEntry.item.keeper,
                requestId: selectedEntry.item.askId,
                revision: selectedEntry.item.revision,
              }}
              currentRevision=${liveRevisionByKey[selectedEntry.key] ?? selectedEntry.item.revision}
              lockedEpoch=${epoch}
              onRefresh=${() => void loadInbox('manual', ['keeper_ask'])}
            >
              <button type="button" className="btn-primary" disabled=${actionDisabled} onClick=${() => void handleAnswerAsk(selectedEntry.item)}>
                답변 제출 (Submit Answer)
              </button>
            <//>
          `}

          ${selectedEntry.kind === 'channel_gate' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--warn">Channel Gate · ${gatePhaseLabel(selectedEntry.item.phase)}</span>
                <h2 className="wk-heading">${selectedEntry.item.toolName}</h2>
              </div>
              <${KeeperBadge} id=${selectedEntry.item.keeper} portrait=${true} />
            </div>
            <div className="wk-kv-grid">
              <div className="wk-kv">
                <span className="wk-kv-k">상태</span>
                <span className="wk-kv-v">${selectedEntry.item.phase === null ? '서버 응답에서 단계를 읽을 수 없음' : approvalPhaseView(selectedEntry.item.phase).detail}</span>
              </div>
            </div>
            <details className="ap-disclosure">
              <summary className="ap-disclosure-trigger">
                <span>판정 세부 정보</span>
                <span aria-hidden="true">▸</span>
              </summary>
              <div className="ap-disclosure-body">
                <div className="wk-kv-grid">
                  <div className="wk-kv">
                    <span className="wk-kv-k">Auto Judge</span>
                    <span className="wk-kv-v mono">${gateDispositionText(selectedEntry.item.disposition)}</span>
                  </div>
                  <div className="wk-kv">
                    <span className="wk-kv-k">판정 lane</span>
                    <span className="wk-kv-v mono">${gate?.judgeLane ? judgeLaneText(gate.judgeLane) : '판정 lane 확인 불가'}</span>
                  </div>
                </div>
              </div>
            </details>
            ${selectedEntry.item.summaryText && html`<${MarkdownContent} class="wk-notice" text=${selectedEntry.item.summaryText} />`}
            ${selectedEntry.item.keyQuestions.length > 0 && html`
              <ul className="wk-prose">
                ${selectedEntry.item.keyQuestions.map((question, index) => html`
                  <li key=${index}><${MarkdownContent} text=${question} /></li>
                `)}
              </ul>
            `}
            ${selectedEntry.item.rationale && html`<${MarkdownContent} class="wk-prose" text=${selectedEntry.item.rationale} />`}
            ${selectedEntry.item.inputPreview && html`
              <${ApprovalInputPreview} key=${selectedEntry.key}
                source=${selectedEntry.item.inputPreview}
                label="입력 페이로드"
                testId="inbox-gate-input"
              />
            `}
            <div className="wk-field">
              <label htmlFor="gate-reject-reason">거절 사유 (Reject 시 필수)</label>
              <input
                id="gate-reject-reason"
                type="text"
                className="wk-input"
                value=${gateRejectReason}
                onInput=${(e: SyntheticEvent) => setGateRejectReason((e.target as HTMLInputElement).value)}
              />
            </div>
            <label className="wk-check-label">
              <input
                type="checkbox"
                checked=${gateRememberRule}
                onChange=${(e: SyntheticEvent) => setGateRememberRule((e.target as HTMLInputElement).checked)}
              />
              동일 요청 규칙 기억하기
            </label>
            <${TargetLockedAction}
              target=${{
                workspaceId: wsId,
                keeper: selectedEntry.item.keeper,
                requestId: selectedEntry.item.id,
                revision: selectedEntry.item.sequence,
              }}
              currentRevision=${liveRevisionByKey[selectedEntry.key] ?? selectedEntry.item.sequence}
              lockedEpoch=${epoch}
              onRefresh=${() => void loadInbox('manual', ['channel_gate'])}
            >
              <button type="button" className="wk-btn-ok" disabled=${actionDisabled} onClick=${() => void handleGateResolve(selectedEntry.item, 'approve')}>
                승인 (Approve)
              </button>
              <button type="button" className="wk-btn-danger" disabled=${actionDisabled} onClick=${() => void handleGateResolve(selectedEntry.item, 'reject')}>
                거절 (Reject)
              </button>
              ${isBlockedDisposition(selectedEntry.item.disposition)
                && selectedEntry.item.inputHash
                && selectedEntry.item.exactAttempt
                && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    disabled=${actionDisabled}
                    onClick=${() => void handleGateRetryAutoJudge(selectedEntry.item)}
                  >
                    Auto-Judge 재시도
                  </button>
                `}
            <//>
          `}

          ${selectedEntry.kind === 'schedule_failure' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--err">Schedule Failure</span>
                <h2 className="wk-heading">${selectedEntry.item.scheduleId}</h2>
              </div>
              <${KeeperBadge} id="schedule_runner" portrait=${true} />
            </div>
            <div className="wk-notice wk-notice--err" role="alert" data-testid="inbox-schedule-error">
              <strong>${selectedEntry.item.failureLabel}</strong> · ${selectedEntry.item.error}
            </div>
            <div className="wk-kv-grid">
              ${selectedEntry.item.summary && html`
                <div className="wk-kv"><span className="wk-kv-k">예약</span><span className="wk-kv-v">${selectedEntry.item.summary}</span></div>
              `}
              ${selectedEntry.item.target && html`
                <div className="wk-kv"><span className="wk-kv-k">전달 대상</span><span className="wk-kv-v mono">${selectedEntry.item.target}</span></div>
              `}
              ${selectedEntry.item.failedAt && html`
                <div className="wk-kv"><span className="wk-kv-k">실패 시각</span><span className="wk-kv-v tnum">${formatRelativeTime(selectedEntry.item.failedAt)}</span></div>
              `}
              ${selectedEntry.item.attemptId && html`
                <div className="wk-kv"><span className="wk-kv-k">시도 ID</span><span className="wk-kv-v mono">${selectedEntry.item.attemptId}</span></div>
              `}
            </div>
          `}

          ${selectedEntry.kind === 'goal_confirmation' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--warn">Goal Confirmation</span>
                <h2 className="wk-heading">${selectedEntry.goal.title}</h2>
              </div>
              <div className="wk-pane-status-slot" data-testid="goal-conf-evidence-slot">
                ${goalConfEvidence && selectedGoalRead?.kind === 'loading' && html`
                  <span className="wk-status-pill wk-status-pill--info" role="status" title="확인 근거 확인 중…">
                    <${InlineSpinner} size="xs" />
                    <span className="wk-status-pill-text">증거 확인 중…</span>
                  </span>
                `}
                ${goalConfEvidence && selectedGoalRead?.kind !== 'loading' && !goalConfCurrent && html`
                  <span className="wk-status-pill wk-status-pill--warn" role="status" title="확인 근거 · 마지막 조회">
                    <span className="wk-status-pill-text">증거 · 마지막 조회</span>
                  </span>
                `}
              </div>
              <div className="wk-actions">
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => props.onNavigate(entityPath(ROUTE.workGoals, selectedEntry.goal.id))}
                >
                  목표 상세로 이동 →
                </button>
              </div>
            </div>
            ${!goalConfEvidence && selectedGoalRead?.kind === 'loading' && html`
              <div className="wk-notice wk-notice--info" role="status"><${InlineSpinner} /> 확인 근거 불러오는 중…</div>
            `}
            ${selectedGoalRead?.kind === 'failed' && html`
              <div className="wk-notice wk-notice--err" role="alert">${selectedGoalRead.reason}</div>
            `}
            ${goalConfEvidence && html`
              <${MarkdownContent} class="wk-prose" text=${goalConfEvidence.evidence} />
              <${TargetLockedAction}
                target=${{
                  workspaceId: wsId,
                  keeper: goalConfEvidence.actor,
                  requestId: goalConfEvidence.requestId,
                  revision: goalConfEvidence.criterionRevision,
                }}
                currentRevision=${liveRevisionByKey[selectedEntry.key] ?? goalConfEvidence.criterionRevision}
                lockedEpoch=${epoch}
                onRefresh=${() => {
                  if (isCurrent(goalsObs)) void loadGoalConf(selectedEntry.goal.id, goalsObs, true)
                  else void loadInbox('manual', ['goal_confirmation'])
                }}
              >
                <button type="button" className="wk-btn-ok" disabled=${actionDisabled || !goalConfCurrent} onClick=${() => void handleConfirmGoal(goalConfEvidence)}>
                  목표 완료 최종 확정 (Confirm)
                </button>
              <//>
            `}
          `}
        </div>
      `
    : null

  const gateAdminControls = canDecideAdmin
    && gate
    && filter === 'channel_gate'
    && (gate.gateMode !== null || gate.gateModeError !== null || gate.externalGateMode !== null || gate.externalGateModeError !== null || gate.approvalRules.length > 0 || gate.rulesError !== null)
    ? html`
        <details className="ap-disclosure wk-inset" data-testid="inbox-gate-controls">
          <summary>
            Gate 모드 & 저장된 승인 규칙 (${gate.approvalRules.length})
          </summary>
          <div className="wk-stack-1 wk-mt-1">
            ${gate.gateModeError !== null && html`
              <div className="wk-notice wk-notice--err" role="alert">워크스페이스 Gate 모드 상태 오류 · ${gate.gateModeError}</div>
            `}
            ${gate.gateMode !== null && html`
              <div className="wk-row-wrap">
                <span className="wk-muted-sm">워크스페이스 Gate:</span>
                <select
                  aria-label="워크스페이스 Gate 모드"
                  className="wk-select"
                  value=${gate.gateMode}
                  disabled=${busy}
                  onChange=${(e: SyntheticEvent) => {
                    const sel = e.target as HTMLSelectElement
                    const prev = gate.gateMode
                    const next = parseGateModeValue(sel.value)
                    if (!next || !prev || next === prev) return
                    if (next === 'always_allow') {
                      sel.value = prev
                      setPendingAlwaysAllow('workspace')
                      return
                    }
                    setPendingAlwaysAllow(null)
                    void handleSetGateMode('workspace', next, prev, sel)
                  }}
                >
                  ${GATE_MODES.map((mode) => html`<option key=${mode} value=${mode}>${gateModeLabel(mode)}</option>`)}
                </select>
                ${pendingAlwaysAllow === 'workspace' && html`
                  <span className="wk-row-wrap" data-testid="confirm-always-allow-workspace">
                    <span className="wk-muted-sm">모든 Gate 요청을 자동 허용할까요?</span>
                    <button
                      type="button"
                      className="wk-btn-danger"
                      disabled=${busy}
                      onClick=${() => {
                        if (gate.gateMode) void handleSetGateMode('workspace', 'always_allow', gate.gateMode)
                      }}
                    >
                      자동 허용 확인
                    </button>
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${busy}
                      onClick=${() => setPendingAlwaysAllow(null)}
                    >
                      취소
                    </button>
                  </span>
                `}
              </div>
            `}
            ${gate.externalGateModeError !== null && html`
              <div className="wk-notice wk-notice--err" role="alert">외부 서비스 Gate 모드 상태 오류 · ${gate.externalGateModeError}</div>
            `}
            ${gate.externalGateMode !== null && html`
              <div className="wk-row-wrap">
                <span className="wk-muted-sm">외부 서비스 Gate:</span>
                <select
                  aria-label="외부 서비스 Gate 모드"
                  className="wk-select"
                  value=${gate.externalGateMode}
                  disabled=${busy}
                  onChange=${(e: SyntheticEvent) => {
                    const sel = e.target as HTMLSelectElement
                    const prev = gate.externalGateMode
                    const next = parseGateModeValue(sel.value)
                    if (!next || !prev || next === prev) return
                    if (next === 'always_allow') {
                      sel.value = prev
                      setPendingAlwaysAllow('external')
                      return
                    }
                    setPendingAlwaysAllow(null)
                    void handleSetGateMode('external', next, prev, sel)
                  }}
                >
                  ${GATE_MODES.map((mode) => html`<option key=${mode} value=${mode}>${gateModeLabel(mode)}</option>`)}
                </select>
                ${pendingAlwaysAllow === 'external' && html`
                  <span className="wk-row-wrap" data-testid="confirm-always-allow-external">
                    <span className="wk-muted-sm">외부 Gate 요청을 모두 자동 허용할까요?</span>
                    <button
                      type="button"
                      className="wk-btn-danger"
                      disabled=${busy}
                      onClick=${() => {
                        if (gate.externalGateMode) void handleSetGateMode('external', 'always_allow', gate.externalGateMode)
                      }}
                    >
                      자동 허용 확인
                    </button>
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${busy}
                      onClick=${() => setPendingAlwaysAllow(null)}
                    >
                      취소
                    </button>
                  </span>
                `}
              </div>
            `}
            ${gate.rulesError !== null && html`
              <div className="wk-notice wk-notice--err" role="alert">승인 규칙 조회 불가 · ${gate.rulesError}</div>
            `}
            ${gate.approvalRules.length > 0 && html`
              <div className="wk-stack-1" data-testid="inbox-gate-rules">
                ${gate.approvalRules.map((rule) => html`
                  <div key=${rule.id} className="wk-kv">
                    <div className="wk-row-top">
                      <span className="mono">${rule.keeper_name} · ${rule.tool_name}</span>
                      <span className="mono wk-sub-id">${rule.id}</span>
                    </div>
                    <${TargetLockedAction}
                      target=${{
                        workspaceId: wsId,
                        keeper: rule.keeper_name,
                        requestId: rule.id,
                        revision: rule.request_fingerprint.slice(0, 12),
                      }}
                      lockedEpoch=${epoch}
                      onRefresh=${() => void loadInbox('manual', ['channel_gate'])}
                    >
                      <button
                        type="button"
                        className="wk-btn-danger"
                        disabled=${busy}
                        onClick=${() => void handleDeleteApprovalRule(rule)}
                      >
                        규칙 삭제
                      </button>
                    <//>
                  </div>
                `)}
              </div>
            `}
          </div>
        </details>
      `
    : null

  return html`
    <div className="wk-inbox-shell">
      ${chipsBar}
      ${accessNotice}
      ${gateAdminControls}
      <div className="wk-pane-grow">
        <${MasterDetail}
          splitId="work-inbox"
          master=${masterPane}
          detail=${linkedAskAbsent ? html`<${LinkedItemAbsent} kind="Keeper 질문" id=${linkedAskId!} class="wk-notice wk-notice--warn wk-inset" />` : detailPane}
          hasSelection=${selectedEntry !== null || linkedAskAbsent}
          selectionKey=${selectedKey}
          linkedKey=${linkedKey}
          showMasterOnUnlink=${true}
          onReturnToList=${leaveLinkedAsk}
          onDetailVisibilityChange=${setDetailVisible}
          masterLabel="HITL 대기열"
          detailLabel="HITL 승인 상세"
          emptyDetail=${html`<div className="wk-detail-pad">${decisionErrorNotice}<span className="dtable-absent">처리할 항목을 선택하세요.</span></div>`}
        />
      </div>
    </div>
  `
}
