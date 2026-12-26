/**
 * `2 Work > Unified Inbox` Tab (`inbox-tab.ts`)
 *
 * - What waits for the operator on the dashboard, longest wait first: Tool Approvals, Keeper and Add-on Asks,
 *   Channel Gate, Goal Confirmations and failed schedule dispatches, with the 24h decisions log (`DataTable`).
 *   The TUI builds its own queue (`Attention`): approvals come first there and it has no schedule failures.
 * - `canAccessMemberWorkspace` opens the inbox. Who may answer a tool approval or a Keeper's question is each row's
 *   `viewerCanAnswer`, which the server decides per Keeper; Gate requests and Goal confirmations are Admin only.
 * - Strict `decodeGoalConfirmation()` + per-effect `AbortController` race guard.
 * - What is put down for a Keeper's question outlasts this screen (`shell/ask-progress.ts`).
 * - EVERY Approve / Deny / Answer / Confirm mutation strictly wrapped in `TargetLockedAction`.
 * - The next request takes the place of an answered one, so what is left of a press decides nothing (`decide`).
 * - No request takes the place of one that somebody else answered while it was open: the viewer picks the next.
 * - A decision holds only its own request. One that gets no answer leaves the others open, and is given up in time.
 */

import { html } from '../../lib/html'
import { ADDON_ASKS_KEY, addonAsks, addonAskKey, loadAddonAsks, watchAddonAsks } from '../../api/addon-asks'
import { StudyInvite } from '../runtime/study-invite'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../lib/copy'
import { isDismissEscape, isEditableTarget, isImeComposing, preventRepeatedEnter } from '../../lib/keyboard'
import { useSettled } from '../../lib/settled-press'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { ReadState, type ListRead } from '../../components/common/read-state'
import { MarkdownContent } from '../../components/common/markdown-renderer'
import { graphql } from 'relay-runtime'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type { DashboardGateQuery } from '../../__generated__/DashboardGateQuery.graphql'
import type { DashboardGateReadModeStatus_mode$data } from '../../__generated__/DashboardGateReadModeStatus_mode.graphql'
import type { InboxGoalConfirmationsQuery } from '../../__generated__/InboxGoalConfirmationsQuery.graphql'
import { mapRelayGoalToItem, readGoalsTabCoreGoal, relayGoalStoreUnavailableError } from './planning-relay'
import {
  activeWorkspaceId,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  canManageWorkspaceContent,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from '../../core/auth'
import { markViewSynced, subscribeObserverFrames } from '../../core/observer'
import { followReads, noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { useLateRead } from '../../core/late-read'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet, apiMutate, decodeFailed } from '../../core/transport'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { decodeScheduleFailures, scheduleFailuresPath } from './schedule-observation'
import { askProgressOf, sendPutDown, toastOutcome } from '../../shell/ask-progress'
import {
  isMobileViewport, pushShellToast, recordedAsks, refreshPendingHitl, rereadHitlAfterDecision, visibleInboxAsk,
} from '../../shell/shell-state'
import { readOpenKeeperAsks } from '../../api/keeper-asks-read'
import { decisionFailureText, readKeeperToolApprovals } from '../../api/keeper-tool-approvals'
import {
  mapRelayApprovalQueuePhase,
  mapRelayDecisionKind,
  mapRelayDecisionSource,
  mapRelayExactAttempt,
  mapRelayGateMode,
  mapRelayJudgeLaneStrict,
  mapRelaySummaryAttemptDisposition,
  readDashboardGateRaw,
  readRelayExactAttemptData,
  readRelayModeStatusData,
  readRelaySummaryStatusData,
} from '../../api/dashboard-gate-read'
import {
  decodeResolveGateApprovalResponse,
  deleteGateApprovalRule,
  GATE_MODES,
  normalizeGateModeValue,
  retryGateAutoJudge,
  setExternalGateMode,
  setGateMode,
  type ResolveGateApprovalResponse,
} from '../../api/dashboard-gate'
import {
  ADMIN_DECISION_LOCKED,
  approvalPhaseView,
  decisionSourceBadge,
  gateDecisionLabel,
  judgeModelText,
  KEEPER_ANSWER_LOCKED,
} from '../../lib/gate-approval-labels'
import { orderByWait, QueueWait, waitingSinceAskedAt, waitingSinceGateRead, waitingSinceProven } from './inbox-queue'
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
import { ApprovalInputPreview, GateInputPreview } from './approval-input-preview'
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'
import { SettingsLink } from '../settings/settings-link'
import { cableHandoverText, readCableHandover } from './cable-handover'
import { outsideTextQuestion } from './outside-text-question'
import { AddonAskDetail, AddonAskRow, useAddonAskPlaces } from './inbox-addon-asks'
import './inbox.css'
import { ASK_OVER } from './ask-answer'
import { InboxAsk } from './inbox-ask'
import { useInboxSelection, useItemFocus } from './inbox-selection'
import { addonAskKey, LANE_ADDON_ASKS_KEY, readLaneAddonAsks } from '../runtime/addon-asks-read'
import type { LaneAddonAsksResponse } from '../runtime/types'
import { TargetLockedAction } from '../../components/primitives/target-locked-action'
import { VirtualList } from '../../components/primitives/virtual-list'
import {
  decodeGoalConfirmation,
  readWorkspacePrecondition,
  type GatePendingItem,
  type GateResolvedAuditRow,
  type GoalConfirmationEvidence,
  type GoalItem,
  type InboxEntry,
  type KeeperAskItem,
  toolApprovalTimeout,
  type AskQuestionItem,
  type ToolApprovalWait,
  type WorkspaceViewProps,
} from './types'
import { ROUTE, entityPath, inboxItemPath } from '../../routes/paths'
import { isRecord } from '../../lib/type-guards'
import { asFiniteNumber, asNonEmptyString, asSafeInt } from '../../lib/json-coerce'

type InboxSource = InboxEntry['kind']
type InboxFilter = 'all' | InboxSource | 'audit'
const allInboxSources: readonly InboxSource[] = ['tool_approval', 'keeper_ask', 'addon_ask', 'channel_gate', 'goal_confirmation', 'schedule_failure']
// One array for every render: the load and the effects below are keyed on which sources a
// session may read, and a new empty array each render would start them again without end.
const memberInboxSources = allInboxSources.filter((source) => source !== 'addon_ask')
const noInboxSources: readonly InboxSource[] = []
const emptyRows: readonly never[] = []

type GoalEvidenceRead = {
  readonly epoch: number
  readonly goalId: string
  readonly evidence: GoalConfirmationEvidence | null
} & (
  | { readonly kind: 'loading' }
  | { readonly kind: 'value'; readonly evidence: GoalConfirmationEvidence }
  | { readonly kind: 'failed'; readonly reason: string }
)

/** A wait without a tool call id names no call an operator could answer, so it is not listed. */
async function readToolApprovalWaits(signal: AbortSignal, reason: FetchReason): Promise<Result<ToolApprovalWait[], ApiError>> {
  const res = await readKeeperToolApprovals({ signal, noStore: reason === 'manual' })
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
      viewerCanAnswer: row.viewerCanAnswer,
    })
  }
  return ok(waits)
}

async function readOpenKeeperAsksRelay(signal: AbortSignal): Promise<Result<KeeperAskItem[], ApiError>> {
  const res = await readOpenKeeperAsks({ signal })
  if (!res.ok) return res
  return ok(res.value.filter((ask) => ask.questions.length > 0))
}

/** A call held for others' text that the judge may not answer, while the workspace mode lets it answer such calls. */
function personAnswersDespiteMode(item: GatePendingItem, mode: GateMode | null): boolean {
  return item.outsideText !== null && item.phase === 'queued' && item.waitsForPerson
    && (mode === 'auto_judge' || mode === 'always_allow')
}

/** A Gate mode in the words a person reads; the server keeps its own name. */
function gateModeLabel(mode: GateMode): string {
  switch (mode) {
    case 'manual': return '사람이 하나씩 승인합니다'
    case 'auto_judge': return '판정 모델이 승인할지 정합니다'
    case 'always_allow': return '모두 자동으로 허용합니다'
  }
}

/** When the server files a held call for a person only. It decides once, as the
 *  call is filed, and the row does not say which case it was. */
const PERSON_ONLY_CASES: readonly string[] = [
  '초대 사용자가 요청한 일일 때',
  '일을 시킨 사람을 확인하지 못했을 때',
  'Slack에서 받은 일이 승인을 요구할 때',
  `요청이 올라올 때 승인 방식이 「${gateModeLabel('manual')}」였거나, 승인 방식을 읽지 못했을 때`,
  'Patchbay의 승인 규칙을 읽지 못했을 때',
]

function isBlockedDisposition(
  disposition: GatePendingItem['disposition'],
): disposition is KeeperBlockedSummaryAttemptDisposition {
  return disposition !== null
    && (disposition.code === 'identity_unbound'
      || disposition.code === 'persistence_uncertain'
      || disposition.code === 'pre_worker_unavailable')
}

export interface InboxGatePayload {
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
}

function mapInboxModeStatus(
  raw: DashboardGateReadModeStatus_mode$data | null | undefined,
): { mode: GateMode | null; error: string | null } {
  if (!raw) return { mode: null, error: null }
  switch (raw.__typename) {
    case 'DashboardGateModeReady':
      return { mode: mapRelayGateMode(raw.mode), error: null }
    case 'DashboardGateModeUnavailable': {
      const detail = asNonEmptyString(raw.readError) ?? 'unavailable'
      return { mode: mapRelayGateMode(raw.mode), error: `unavailable: ${detail}` }
    }
    case 'DashboardGateModeInvalid': {
      const detail = asNonEmptyString(raw.readError) ?? 'invalid'
      return { mode: mapRelayGateMode(raw.mode), error: `invalid: ${detail}` }
    }
    default: {
      const unnamed: '%other' = raw.__typename
      return { mode: null, error: `알 수 없는 Gate 모드 형식입니다: ${String(unnamed)}` }
    }
  }
}

export function mapRelayDashboardGateToInbox(
  gate: DashboardGateQuery['response']['dashboardGate'] | null | undefined,
): InboxGatePayload {
  if (!gate) throw new Error('채널 Gate 응답 형식이 잘못되었습니다.')

  let queueError: string | null = null
  let pending: GatePendingItem[] = []
  const rawQueue = gate.approvalQueue
  if (!rawQueue) {
    queueError = '응답에서 대기 목록을 확인할 수 없습니다.'
  } else {
    switch (rawQueue.__typename) {
      case 'DashboardGateApprovalQueueUnavailable':
        queueError = asNonEmptyString(rawQueue.operatorDetail) ?? asNonEmptyString(rawQueue.title) ?? 'unavailable'
        break
      case 'DashboardGateApprovalQueueReady': {
        if (!Array.isArray(rawQueue.items as unknown)) {
          queueError = '응답에서 대기 목록을 확인할 수 없습니다.'
          break
        }
        const items: GatePendingItem[] = []
        for (const row of rawQueue.items) {
          const id = asNonEmptyString(row?.approvalId)
          const keeper = asNonEmptyString(row?.keeperName)
          const toolName = asNonEmptyString(row?.toolName)
          const sequence = asSafeInt(row?.sequence)
          if (!id || !keeper || !toolName || sequence === null || sequence <= 0) {
            queueError = '대기 목록에 서버 계약과 다른 줄이 있습니다(id·keeper_name·tool_name·sequence).'
            items.length = 0
            break
          }
          const summaryStatus = row.summaryStatus ? readRelaySummaryStatusData(row.summaryStatus) : null
          let summaryText: string | null = null
          let rationale: string | null = null
          let keyQuestions: string[] = []
          if (summaryStatus) {
            switch (summaryStatus.__typename) {
              case 'DashboardGateSummaryAvailable':
                summaryText = asNonEmptyString(summaryStatus.summary?.contextSummary)
                rationale = asNonEmptyString(summaryStatus.summary?.rationale)
                keyQuestions = Array.isArray(summaryStatus.summary?.keyQuestions as unknown)
                  ? summaryStatus.summary.keyQuestions.flatMap((q) => (typeof q === 'string' && q.trim() ? [q] : []))
                  : []
                break
              case 'DashboardGateSummaryNotRequested':
              case 'DashboardGateSummaryPending':
              case 'DashboardGateSummaryFailed':
                break
              default: {
                const unnamed: '%other' = summaryStatus.__typename
                void unnamed
                break
              }
            }
          }
          const input = asNonEmptyString(row.inputJson)
          items.push({
            id,
            keeper,
            toolName,
            outsideText: outsideTextQuestion(toolName, input),
            cableHandover: readCableHandover(row.cableHandover),
            input,
            inputMasked: row.inputMasked,
            originalInput: row.originalInputJson ?? null,
            waitingSec: asFiniteNumber(row.waitingSec),
            requestedAt: asFiniteNumber(row.requestedAt),
            phase: mapRelayApprovalQueuePhase(row.phase),
            waitsForPerson: row.waitsForPerson,
            disposition: mapRelaySummaryAttemptDisposition(row.summaryAttemptDisposition),
            inputHash: asNonEmptyString(row.inputHash),
            exactAttempt: row.exactAttempt
              ? mapRelayExactAttempt(readRelayExactAttemptData(row.exactAttempt))
              : null,
            sequence,
            taskId: asNonEmptyString(row.taskId),
            goalId: asNonEmptyString(row.goalId),
            summaryText,
            rationale,
            keyQuestions,
          })
        }
        pending = items
        break
      }
      default: {
        const unnamed: '%other' = rawQueue.__typename
        queueError = `알 수 없는 채널 Gate 대기열 응답 형식입니다: ${String(unnamed)}`
        break
      }
    }
  }

  let auditError: string | null = null
  let resolved: GateResolvedAuditRow[] = []
  let auditPartial = false
  const rawResolved = gate.recentResolved
  if (!rawResolved) {
    auditError = '응답에서 결정 이력을 확인할 수 없습니다.'
  } else {
    switch (rawResolved.__typename) {
      case 'DashboardGateRecentResolvedUnavailable':
        auditError = asNonEmptyString(rawResolved.error) ?? 'unavailable'
        break
      case 'DashboardGateRecentResolvedReady': {
        if (!Array.isArray(rawResolved.items as unknown)) {
          auditError = '응답에서 결정 이력을 확인할 수 없습니다.'
          break
        }
        const rows: GateResolvedAuditRow[] = []
        for (const row of rawResolved.items) {
          const id = asNonEmptyString(row?.approvalId)
          const keeper = asNonEmptyString(row?.keeperName)
          const toolName = asNonEmptyString(row?.toolName)
          const decision = row?.decisionKind ? mapRelayDecisionKind(row.decisionKind) : null
          const seconds = asFiniteNumber(row?.resolvedAt)
          const date = seconds === null || seconds < 0 ? null : new Date(seconds * 1000)
          const reason = asNonEmptyString(row?.decisionReason)
          const reasonFits = decision === 'approve'
            ? row.decisionReason === null
            : reason !== null
          if (!id || !keeper || !toolName || decision === null || date === null || Number.isNaN(date.getTime()) || !reasonFits) {
            auditError = '결정 이력에 서버 계약과 다른 줄이 있습니다(id·keeper_name·tool_name·decision_kind·resolved_at).'
            rows.length = 0
            break
          }
          rows.push({
            id,
            keeper,
            // An outside-text review is recorded under its own operation.
            toolName: asNonEmptyString(row.heldTool) ?? toolName,
            decision,
            decisionSource: row.decisionSource ? mapRelayDecisionSource(row.decisionSource) : null,
            reason,
            actor: asNonEmptyString(row.actor),
            resolvedAt: date.toISOString(),
          })
        }
        resolved = rows
        auditPartial =
          rawResolved.page?.truncated === true || rawResolved.page?.scanExhausted === true
        break
      }
      default: {
        const unnamed: '%other' = rawResolved.__typename
        auditError = `알 수 없는 결정 이력 응답 형식입니다: ${String(unnamed)}`
        break
      }
    }
  }

  let rulesError: string | null = null
  let approvalRules: KeeperApprovalRule[] = []
  const rawRules = gate.approvalRules
  if (rawRules) {
    switch (rawRules.__typename) {
      case 'DashboardGateApprovalRulesUnavailable':
        rulesError = asNonEmptyString(rawRules.error) ?? 'unavailable'
        break
      case 'DashboardGateApprovalRulesReady': {
        if (Array.isArray(rawRules.rules as unknown)) {
          const rules: KeeperApprovalRule[] = []
          for (const entry of rawRules.rules) {
            const id = asNonEmptyString(entry?.ruleId)
            const keeperName = asNonEmptyString(entry?.keeperName)
            const toolName = asNonEmptyString(entry?.toolName)
            const requestFingerprint = asNonEmptyString(entry?.requestFingerprint)
            const createdBy = entry?.createdBy === null ? '' : asNonEmptyString(entry?.createdBy)
            const sourceApprovalId =
              entry?.sourceApprovalId === null ? '' : asNonEmptyString(entry?.sourceApprovalId)
            const createdAt = asFiniteNumber(entry?.createdAt)
            const expiresAt = entry?.expiresAt === null ? null : asFiniteNumber(entry?.expiresAt)
            if (
              !id
              || !keeperName
              || !toolName
              || !requestFingerprint
              || createdBy === null
              || sourceApprovalId === null
              || createdAt === null
              || (entry.expiresAt !== null && expiresAt === null)
            ) {
              rulesError = '승인 규칙에 서버 계약과 다른 줄이 있습니다(id·keeper_name·tool_name·request_fingerprint·created_by·source_approval_id·created_at·expires_at).'
              rules.length = 0
              break
            }
            rules.push({
              id,
              keeper_name: keeperName,
              tool_name: toolName,
              request_fingerprint: requestFingerprint,
              created_at: createdAt,
              created_by: createdBy,
              source_approval_id: sourceApprovalId,
              expires_at: expiresAt,
            })
          }
          approvalRules = rules
        }
        break
      }
      default: {
        const unnamed: '%other' = rawRules.__typename
        rulesError = `알 수 없는 승인 규칙 응답 형식입니다: ${String(unnamed)}`
        break
      }
    }
  }

  const hitl = gate.hitl
  const judgeLane = hitl?.judgeLane ? mapRelayJudgeLaneStrict(hitl.judgeLane) : null
  const wsModeDecoded = mapInboxModeStatus(hitl?.gateMode ? readRelayModeStatusData(hitl.gateMode) : null)
  const extModeDecoded = mapInboxModeStatus(
    hitl?.externalGateMode ? readRelayModeStatusData(hitl.externalGateMode) : null,
  )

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

export async function readInboxDashboardGate(
  signal?: AbortSignal,
  fetchImpl?: typeof fetch,
  noStore = false,
): Promise<Result<InboxGatePayload, ApiError>> {
  const res = await readDashboardGateRaw({ signal, fetchImpl, noStore })
  if (!res.ok) return res
  try {
    return ok(mapRelayDashboardGateToInbox(res.value))
  } catch (cause) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'schema_drift',
      message: cause instanceof Error ? cause.message : String(cause),
      retryable: false,
      cause,
    })
  }
}

const inboxGoalConfirmationsQuery = graphql`
  query InboxGoalConfirmationsQuery {
    planning {
      __typename
      ... on PlanningSnapshot {
        goals {
          ...GoalsTabCoreGoal_goal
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
      return err(decodeFailed('계획 응답에서 Goal 목록을 확인할 수 없습니다.', 'invalid_planning_union'))
    }
    const goals: GoalItem[] = []
    for (const ref of planning.goals) {
      const item = mapRelayGoalToItem(readGoalsTabCoreGoal(ref))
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

/**
 * `writeTopics` are the names this dashboard's own writes invalidate. The tool approvals and the asks have none:
 * the alias table in `observer.ts` also makes `tool_approval` and `ask` of raw Keeper events that read neither list
 * again, so a list filed under them would stay stale. Their own writes here read the list at once, and the
 * server's `tool_approval_waits` or `keeper_asks` notice follows every change, the Shell's decisions included.
 */
const inboxReads = {
  addon_ask: { key: ADDON_ASKS_KEY, label: 'Add-on 질문' },
  tool_approval: {
    key: 'work:inbox:tool-approvals',
    label: '도구 승인',
    path: '/graphql',
    writeTopics: [],
    decode: (): ToolApprovalWait[] => {
      throw new Error('tool_approval reads via readToolApprovalWaits')
    },
  },
  keeper_ask: {
    key: 'work:inbox:keeper-asks',
    label: 'Keeper 질문',
    path: '/graphql',
    writeTopics: [],
    decode: (): KeeperAskItem[] => {
      throw new Error('keeper_ask reads via readOpenKeeperAsksRelay')
    },
  },
  addon_ask: { key: LANE_ADDON_ASKS_KEY, label: 'Add-on 질문' },
  channel_gate: {
    key: 'work:inbox:channel-gate',
    label: '채널 Gate 대기열',
    path: '/graphql',
    writeTopics: [],
    decode: (): InboxGatePayload => {
      throw new Error('channel_gate reads via readInboxDashboardGate')
    },
  },
  goal_confirmation: {
    key: 'work:inbox:goal-confirmations',
    label: 'Goal 완료 확인',
    path: '/graphql',
    writeTopics: ['goals'],
    decode: (): GoalItem[] => {
      throw new Error('goal_confirmation reads via readAwaitingGoalsRelay')
    },
  },
  schedule_failure: {
    key: 'work:inbox:schedule-failures',
    label: '예약 전달 실패',
    path: scheduleFailuresPath,
    writeTopics: ['schedules'],
    decode: decodeScheduleFailures,
  },
}

export function gatePhaseLabel(phase: ApprovalQueuePhase | null): string {
  return phase === null ? '● 단계 확인 불가' : approvalPhaseView(phase).label
}

/** A queued row no judge will start reads as one a person answers. */
function gateRowPhase(item: GatePendingItem): { readonly label: string; readonly detail: string } {
  if (item.phase === null) return { label: gatePhaseLabel(null), detail: '서버 응답에서 단계를 읽을 수 없음' }
  if (item.phase === 'queued' && item.waitsForPerson) return { label: '● 사람 답 대기', detail: '사람의 답을 기다립니다' }
  return approvalPhaseView(item.phase)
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
    case 'unbounded':
      return '응답 대기 중 (만료 없음)'
    case 'pending':
      return `${formatDuration(timeout.remainingSec)} 뒤 시간 초과 (대기 한도 ${formatDuration(timeout.timeoutSec)})`
    case 'expired':
      return `${formatDuration(timeout.overdueSec)} 전에 대기 한도 지남 (대기 한도 ${formatDuration(timeout.timeoutSec)})`
  }
}

/**
 * The server reads each list follows by the notices that name them (RFC a-notice-names-the-read-that-changed
 * §3.4). The Channel Gate list reads the queue, the rules and both Gate modes together. The schedule failures
 * are read from the schedule ledger.
 */
const INBOX_SOURCE_READS: Readonly<Record<InboxSource, readonly ServerRead[]>> = {
  tool_approval: ['tool_approvals'],
  keeper_ask: ['keeper_asks'],
  addon_ask: [], // One shared watchAddonAsks subscription with the shell and installation view.
  channel_gate: ['gate_queue', 'gate_policy'],
  goal_confirmation: ['goals'],
  schedule_failure: ['schedules'],
}

/**
 * The raw event that says a Channel Gate request was decided, by anyone. A request's id, input and sequence never
 * change while it waits, so the other approval events change nothing an operator is about to answer.
 * The notices above decide every reread; this event does not (RFC §3.9).
 */
const GATE_DECIDED_EVENT = 'approval:resolved'

const keyPrefixBySource: Readonly<Record<InboxSource, string>> = {
  tool_approval: 'tool', keeper_ask: 'ask', addon_ask: 'addon', channel_gate: 'gate', goal_confirmation: 'goal', schedule_failure: 'schedule',
}

/** What an Inbox link that names an item no longer waiting says it pointed at. */
const linkedItemKind: Readonly<Record<InboxSource, string>> = {
  tool_approval: '도구 승인', keeper_ask: 'Keeper 질문', addon_ask: 'Add-on 질문', channel_gate: 'Gate 승인',
  goal_confirmation: 'Goal 완료 확인', schedule_failure: '예약 실패',
}

/** The list an Inbox link's item is from: a link that names none is to a
 *  Keeper's question. Null for a list this Inbox does not have. */
function linkedInboxSource(source: string | undefined): InboxSource | null {
  if (source === undefined) return 'keeper_ask'
  return allInboxSources.find((known) => known === source) ?? null
}

function inboxEntryId(entry: InboxEntry): string {
  switch (entry.kind) {
    case 'tool_approval': return entry.item.approvalId
    case 'keeper_ask': return entry.item.askId
    case 'addon_ask': return addonAskKey(entry.item)
    case 'channel_gate': return entry.item.id
    case 'goal_confirmation': return entry.goal.id
    case 'schedule_failure': return entry.item.scheduleId
  }
}

function inboxSummary(entry: InboxEntry) {
  switch (entry.kind) {
    case 'tool_approval':
      return { badgeLabel: '도구 승인', title: `${entry.item.tool} — ${entry.item.question || '도구 실행 승인'}`, keeper: entry.item.keeper }
    case 'keeper_ask':
      return { badgeLabel: 'Keeper 질문', title: entry.item.questions[0]?.header ?? entry.item.askId, keeper: entry.item.keeper }
    case 'addon_ask':
      return { badgeLabel: entry.item.study ? '퀴즈' : 'Add-on 질문', title: entry.item.title, keeper: null }
    case 'channel_gate':
      return { badgeLabel: '채널 Gate', title: `${heldToolName(entry.item)} · ${gateRowPhase(entry.item).label}`, keeper: entry.item.keeper }
    case 'goal_confirmation':
      return { badgeLabel: 'Goal 확인', title: entry.goal.title, keeper: 'verifier' }
    case 'schedule_failure':
      return { badgeLabel: '예약 실패', title: `${entry.item.scheduleId} — ${entry.item.error}`, keeper: 'schedule_runner' }
  }
}

function refreshInboxSource(source: InboxSource, reason: FetchReason) {
  if (source === 'addon_ask') return loadAddonAsks(reason)
  const read = inboxReads[source]
  // Filed under the names of its notices too: a notice that comes while the Inbox is closed has the
  // list read again when the Inbox opens.
  const topics = [...read.writeTopics, ...noticeNamesFor(INBOX_SOURCE_READS[source])]
  return resourceCache.fetch<unknown>(read.key, (signal) => {
    if (source === 'goal_confirmation') return readAwaitingGoalsRelay(signal)
    if (source === 'tool_approval') return readToolApprovalWaits(signal, reason)
    if (source === 'keeper_ask') return readOpenKeeperAsksRelay(signal)
    if (source === 'channel_gate') return readInboxDashboardGate(signal, undefined, reason === 'manual')
    return apiGet<unknown>(read.path, { signal, decode: read.decode })
  }, { ttlMs: 8_000, topics, reason })
}

function isCurrent(observation: Observed<unknown>, problem?: string | null): boolean {
  return observation.kind === 'value' && !observation.stale && problem == null
}

/** A value the list may show as the current one: a re-read of it may be out,
 *  but none has failed, and it is not `doubted`: late (late-read.ts), or stale
 *  since before the view opened. */
function isShown(observation: Observed<unknown>, doubted: boolean, problem?: string | null): boolean {
  return observation.kind === 'value' && !observation.refreshError && !doubted && problem == null
}

function isStaleValue(observation: Observed<unknown>): boolean {
  return observation.kind === 'value' && observation.stale
}

/** Whether [session] may decide [entry], as the route its decision posts to does. */
function canDecideInboxEntry(entry: InboxEntry, session: AuthSession): boolean {
  switch (entry.kind) {
    case 'tool_approval':
    case 'keeper_ask':
      return entry.item.viewerCanAnswer
    case 'addon_ask':
      return canManageWorkspaceContent(session)
    case 'channel_gate':
    case 'goal_confirmation':
    case 'schedule_failure':
      return canAccessAdmin(session)
  }
}

function matchesSearchText(fields: readonly (string | null | undefined)[], normalizedSearch: string): boolean {
  return fields.some((field) => field != null && field.toLowerCase().includes(normalizedSearch))
}

function questionTexts(questions: readonly AskQuestionItem[]): readonly (string | null)[] {
  return questions.flatMap((q) => [
    q.questionId,
    q.header,
    q.prompt,
    q.freeTextHint,
    ...q.choices.flatMap((c) => [c.label, c.description]),
  ])
}

function inboxEntryMatchesSearch(entry: InboxEntry, normalizedSearch: string): boolean {
  switch (entry.kind) {
    case 'tool_approval':
      return matchesSearchText([
        entry.item.keeper,
        entry.item.tool,
        entry.item.approvalId,
        entry.item.toolCallId,
        entry.item.question,
        entry.item.because,
        entry.item.argsPreview,
        'tool approval',
        '도구 승인',
      ], normalizedSearch)
    case 'addon_ask':
      return matchesSearchText([
        entry.item.title, entry.item.ask_id, entry.item.declaration_id, entry.item.context, entry.item.keeper?.name,
        'Add-on 질문', entry.item.study && '퀴즈',
        ...entry.item.questions.flatMap((q) => [q.header, q.prompt, ...q.choices.map((choice) => choice.label)]),
      ], normalizedSearch)
    case 'keeper_ask':
      return matchesSearchText([
        entry.item.keeper,
        entry.item.askId,
        entry.item.context,
        'keeper ask',
        '질문',
        ...questionTexts(entry.item.questions),
      ], normalizedSearch)
    case 'addon_ask':
      return matchesSearchText([
        entry.item.title,
        entry.item.declaration_id,
        entry.item.ask_id,
        entry.item.context,
        'add-on ask',
        '질문',
        ...questionTexts(entry.item.questions),
      ], normalizedSearch)
    case 'channel_gate':
      return matchesSearchText([
        entry.item.id,
        entry.item.keeper,
        entry.item.toolName,
        entry.item.outsideText?.tool,
        entry.item.taskId,
        entry.item.goalId,
        entry.item.summaryText,
        entry.item.rationale,
        entry.item.input,
        gateRowPhase(entry.item).label,
        gateDispositionText(entry.item.disposition),
        'channel gate',
        ...entry.item.keyQuestions,
      ], normalizedSearch)
    case 'goal_confirmation':
      return matchesSearchText([
        entry.goal.id,
        entry.goal.title,
        entry.goal.measureText,
        entry.goal.procedure,
        'goal confirm',
        '목표 완료 확인',
        'verifier',
      ], normalizedSearch)
    case 'schedule_failure':
      return matchesSearchText([
        entry.item.scheduleId,
        entry.item.scheduleInstanceId,
        entry.item.attemptId,
        entry.item.summary,
        entry.item.target,
        entry.item.error,
        entry.item.failureLabel,
        'schedule failure',
        '예약 전달 실패',
        'schedule_runner',
      ], normalizedSearch)
  }
}

/** The tool the row holds. A row whose request cannot be read keeps its operation. */
const heldToolName = (item: GatePendingItem) => item.outsideText?.tool ?? item.toolName

function auditRowMatchesSearch(row: GateResolvedAuditRow, normalizedSearch: string): boolean {
  return matchesSearchText([
    row.id,
    row.keeper,
    row.toolName,
    row.actor,
    row.reason,
    row.decision,
    gateDecisionLabel(row.decision),
    row.decisionSource,
    decisionSourceBadge(row.decisionSource)?.label,
  ], normalizedSearch)
}

const GATE_REJECT_REASON_ID = 'gate-reject-reason'

/** What the Inbox says over an item that left its list while it was open. */
function overText(entry: InboxEntry, decisions: readonly GateResolvedAuditRow[]): string {
  switch (entry.kind) {
    case 'addon_ask':
    case 'keeper_ask': return ASK_OVER
    case 'schedule_failure': return '이제 목록에 없는 실패입니다.'
    case 'channel_gate': return decisions.some(({ id }) => id === entry.item.id)
      ? '이미 끝난 요청입니다. 결과는 「24시간 결정」에 있습니다.'
      : '이미 끝난 요청입니다.'
    case 'tool_approval':
    case 'goal_confirmation': return '이미 끝난 요청입니다.'
  }
}

export function InboxTab(props: WorkspaceViewProps) {
  const epoch = sessionEpoch.value
  const inboxRootRef = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(inboxRootRef)
  const [searchQuery, setSearchQuery] = useState('')
  const normalizedSearch = searchQuery.trim().toLowerCase()
  const handleSearchKeyDown = (e: ReactKeyboardEvent<HTMLInputElement>) => {
    if (!isDismissEscape(e)) return
    if (searchQuery !== '') {
      e.preventDefault()
      e.stopPropagation()
      setSearchQuery('')
    } else {
      e.currentTarget.blur()
    }
  }
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const canDecideAdmin = canAccessAdmin(session)
  const [pendingAlwaysAllow, setPendingAlwaysAllow] = useState<'workspace' | 'external' | null>(null)
  const operator = canManageWorkspaceContent(session)
  const availableSources = operator ? allInboxSources : canReadMember ? memberInboxSources : noInboxSources
  const addonObs = addonAsks.value
  const approvalsObs = resourceCache.observeKeepingLastValue<ToolApprovalWait[]>(inboxReads.tool_approval.key).value
  const asksObs = resourceCache.observeKeepingLastValue<KeeperAskItem[]>(inboxReads.keeper_ask.key).value
  const addonAsksObs = resourceCache.observeKeepingLastValue<LaneAddonAsksResponse>(inboxReads.addon_ask.key).value
  const gateObs = resourceCache.observeKeepingLastValue<InboxGatePayload>(inboxReads.channel_gate.key).value
  const goalsObs = resourceCache.observeKeepingLastValue<GoalItem[]>(inboxReads.goal_confirmation.key).value
  const scheduleFailuresObs = resourceCache.observeKeepingLastValue<ReturnType<typeof decodeScheduleFailures>>(inboxReads.schedule_failure.key).value
  const observations = { tool_approval: approvalsObs, keeper_ask: asksObs, addon_ask: addonObs, channel_gate: gateObs, goal_confirmation: goalsObs, schedule_failure: scheduleFailuresObs }
  const lateReads = {
    tool_approval: useLateRead(approvalsObs),
    keeper_ask: useLateRead(asksObs),
    addon_ask: useLateRead(addonObs),
    channel_gate: useLateRead(gateObs),
    goal_confirmation: useLateRead(goalsObs),
    schedule_failure: useLateRead(scheduleFailuresObs),
  }
  const gate = canReadMember && gateObs.kind === 'value' ? gateObs.data : null
  const approvals = canReadMember && approvalsObs.kind === 'value' ? approvalsObs.data : emptyRows
  const installationAsks = operator && addonObs.kind === 'value' ? addonObs.data.asks : emptyRows
  const asks = canReadMember && asksObs.kind === 'value' ? asksObs.data : emptyRows
  const addonAsks = canReadMember && addonAsksObs.kind === 'value' ? addonAsksObs.data.asks : emptyRows
  const placeOfAddonAsk = useAddonAskPlaces(addonAsks)
  const gates = gate?.pending ?? emptyRows
  const audit = gate?.resolved ?? emptyRows
  const goals = canReadMember && goalsObs.kind === 'value' ? goalsObs.data : emptyRows
  const scheduleFailures = canReadMember && scheduleFailuresObs.kind === 'value' ? scheduleFailuresObs.data : emptyRows
  const current: Record<InboxSource | 'audit', boolean> = {
    tool_approval: canReadMember && isCurrent(approvalsObs),
    keeper_ask: canReadMember && isCurrent(asksObs),
    addon_ask: operator && isCurrent(addonObs),
    channel_gate: canReadMember && isCurrent(gateObs, gate?.queueError),
    goal_confirmation: canReadMember && isCurrent(goalsObs),
    schedule_failure: canReadMember && isCurrent(scheduleFailuresObs),
    audit: canReadMember && isCurrent(gateObs, gate?.auditError),
  }
  const [requestedFilter, setFilter] = useState<InboxFilter>('all')
  const sourceFromLink = props.entityId ? linkedInboxSource(props.route.query.source) : null
  const linkedSource = sourceFromLink && availableSources.includes(sourceFromLink) ? sourceFromLink : null
  const linkedKey = linkedSource ? `${keyPrefixBySource[linkedSource]}:${props.entityId}` : null
  const filter = linkedSource ?? requestedFilter
  const filterCurrent = filter === 'all' ? availableSources.every((source) => current[source]) : current[filter]
  // What the list shows. The cache marks a value stale while a re-read of it
  // is out, and the Inbox's sources are re-read every few seconds, each for
  // about half a second: the counts and the empty line keep the last value
  // until a re-read is late, when `ReadState` says so. So do the buttons that
  // decide: each press names its request, and the server refuses one that no
  // longer waits. Marking the view synced and calling a linked item gone still
  // wait for a value that is not stale at all (`current`).
  // `late` counts from when this view opened. A value already stale then went
  // unread while the view was closed, so it shows once a read lands after
  // the open.
  const [opened] = useState(() => ({
    at: Date.now(),
    stale: {
      tool_approval: isStaleValue(approvalsObs),
      keeper_ask: isStaleValue(asksObs),
      addon_ask: isStaleValue(addonObs),
      channel_gate: isStaleValue(gateObs),
      goal_confirmation: isStaleValue(goalsObs),
      schedule_failure: isStaleValue(scheduleFailuresObs),
    } satisfies Record<InboxSource, boolean>,
  }))
  const doubted = (source: InboxSource, observation: Observed<unknown>) => lateReads[source]
    || (opened.stale[source] && observation.kind === 'value' && observation.updatedAt < opened.at)
  const shown: Record<InboxSource | 'audit', boolean> = {
    tool_approval: canReadMember && isShown(approvalsObs, doubted('tool_approval', approvalsObs)),
    keeper_ask: canReadMember && isShown(asksObs, doubted('keeper_ask', asksObs)),
    addon_ask: operator && isShown(addonObs, doubted('addon_ask', addonObs)),
    channel_gate: canReadMember && isShown(gateObs, doubted('channel_gate', gateObs), gate?.queueError),
    goal_confirmation: canReadMember && isShown(goalsObs, doubted('goal_confirmation', goalsObs)),
    schedule_failure: canReadMember && isShown(scheduleFailuresObs, doubted('schedule_failure', scheduleFailuresObs)),
    audit: canReadMember && isShown(gateObs, doubted('channel_gate', gateObs), gate?.auditError),
  }
  // A viewer who may not read the Inbox has no sources, and no sources are
  // not an empty Inbox.
  const allShown = canReadMember && availableSources.every((source) => shown[source])
  const filterShown = filter === 'all' ? allShown : shown[filter]
  const [detailVisible, setDetailVisible] = useState(false)
  const leaveLinkedItem = () => { if (linkedKey) props.onNavigate(ROUTE.workInbox) }

  // A decided request leaves the list at once, although the list as it was last read still has it. By entry key.
  const [decided, setDecided] = useState<ReadonlySet<string>>(new Set())
  const markDecided = useCallback((key: string) => {
    setDecided((before) => before.has(key) ? before : new Set(before).add(key))
  }, [])

  const [rejectReasons, setRejectReasons] = useState<Readonly<Record<string, string>>>({})
  const [gateRememberRule, setGateRememberRule] = useState(false)
  const [goalRead, setGoalRead] = useState<GoalEvidenceRead | null>(null)
  /** The decisions on their way to the server: the entry keys of their items, and null for the approval mode and the rules. */
  const [sending, setSending] = useState<ReadonlySet<string | null>>(new Set())
  /** Why a decision did not come through, by the same keys. It stays with its item until the next try. */
  const [failures, setFailures] = useState<ReadonlyMap<string | null, string>>(new Map())
  /** What the last decision that came through did. */
  const [done, setDone] = useState<string | null>(null)
  /** The next decision takes the place of what was said of the last one, and of its own failure before. */
  const clearNews = (about: string | null) => {
    setFailures((before) => new Map([...before].filter(([key]) => key !== about && key !== null)))
    setDone(null)
  }
  const begin = (about: string | null) => {
    setSending((before) => new Set(before).add(about))
    clearNews(about)
  }
  const end = (about: string | null) => setSending((before) => new Set([...before].filter((key) => key !== about)))
  const goalConfAbortRef = useRef<AbortController | null>(null)
  const rejectedSourceEpoch = useRef(new Map<InboxSource, number>())

  const loadInbox = useCallback(async (reason: FetchReason, sources = availableSources) => {
    if (!isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
    await Promise.all(sources.map(async (source) => {
      const rejected = rejectedSourceEpoch.current
      if (reason === 'sse' && rejected.get(source) === epoch) return
      const result = await refreshInboxSource(source, reason)
      if (!isEpochCurrent(epoch)) return
      if (result.kind === 'failed' && result.error.status === 401) rejected.set(source, epoch)
      if (result.kind === 'value') rejected.delete(source)
    }))
  }, [availableSources, epoch])

  useEffect(() => {
    setDecided(new Set())
    setRejectReasons({})
    setSending(new Set())
    setFailures(new Map())
    setDone(null)
    void loadInbox('mount')
  }, [loadInbox])
  useEffect(() => {
    if (filterCurrent) markViewSynced()
  }, [filter, filterCurrent, approvalsObs, asksObs, addonObs, gateObs, goalsObs])
  useEffect(() => operator ? watchAddonAsks() : undefined, [operator, epoch])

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
    const unsub = subscribeObserverFrames((frame) => {
      if (!isEpochCurrent(epoch)) return
      const data = isRecord(frame.data) ? frame.data : null
      if (data?.type !== GATE_DECIDED_EVENT || !isRecord(data.payload)) return
      const id = asNonEmptyString(data.payload.id)
      if (id !== null) markDecided(`gate:${id}`)
    })
    const followed = [...new Set(availableSources.flatMap((source) => INBOX_SOURCE_READS[source]))]
    const stopFollowing = followReads(followed, (due, cause) => {
      if (!isEpochCurrent(epoch)) return
      // The handshake of a stream that may be behind has marked every cached answer stale.
      if (cause === 'maybe_behind') {
        queueRefresh(availableSources)
        return
      }
      // A name this build does not know marks no cached answer, so each due list is marked here.
      const sources = availableSources.filter((source) => INBOX_SOURCE_READS[source].some((read) => due.includes(read)))
      for (const source of sources) resourceCache.invalidateKey(inboxReads[source].key)
      queueRefresh(sources)
    })
    return () => {
      unsub()
      stopFollowing()
      if (timer !== null) clearTimeout(timer)
    }
  }, [availableSources, epoch, loadInbox, markDecided])

  const gateReadAtMs = gateObs.kind === 'value' ? gateObs.updatedAt : null
  const readEntries = useMemo<readonly InboxEntry[]>(() => {
    const list: InboxEntry[] = []
    for (const item of approvals) {
      list.push({ kind: 'tool_approval', key: `tool:${item.approvalId}`, waitingSinceMs: waitingSinceAskedAt(item.askedAt), item })
    }
    for (const item of asks) {
      list.push({ kind: 'keeper_ask', key: `ask:${item.askId}`, waitingSinceMs: waitingSinceAskedAt(item.askedAt), item })
    }
    for (const item of installationAsks) {
      list.push({ kind: 'addon_ask', key: `addon:${addonAskKey(item)}`, waitingSinceMs: waitingSinceAskedAt(item.asked_at), item })
    }
    for (const item of gates) {
      list.push({ kind: 'channel_gate', key: `gate:${item.id}`, waitingSinceMs: waitingSinceGateRead(item, gateReadAtMs), item })
    }
    for (const goal of goals) {
      list.push({ kind: 'goal_confirmation', key: `goal:${goal.id}`, waitingSinceMs: waitingSinceProven(goal), goal })
    }
    for (const item of scheduleFailures) {
      list.push({
        kind: 'schedule_failure', key: `schedule:${item.scheduleId}`,
        waitingSinceMs: item.failedAt === null ? null : Date.parse(item.failedAt), item,
      })
    }
    return orderByWait(list)
  }, [approvals, asks, installationAsks, gates, goals, scheduleFailures, gateReadAtMs])
  const recorded = recordedAsks.value
  const entries = useMemo(
    () => readEntries.filter((entry) => !decided.has(entry.key) && !(entry.kind === 'keeper_ask' && recorded.has(entry.item.askId))),
    [readEntries, decided, recorded],
  )
  useEffect(() => {
    // One that waits again after it had left the list is a new request.
    const listed = new Set(readEntries.map((entry) => entry.key))
    setDecided((before) => {
      const left = [...before].filter((key) => listed.has(key))
      return left.length === before.size ? before : new Set(left)
    })
  }, [readEntries])
  const countOf = (kind: InboxSource) => entries.filter((entry) => entry.kind === kind).length

  const baseEntries = useMemo(() => {
    if (filter === 'all') return entries
    if (filter === 'audit') return []
    return entries.filter((e) => e.kind === filter)
  }, [entries, filter])

  const filteredEntries = useMemo(() => {
    if (normalizedSearch === '') return baseEntries
    return baseEntries.filter((e) => inboxEntryMatchesSearch(e, normalizedSearch))
  }, [baseEntries, normalizedSearch])

  const filteredAudit = useMemo(() => {
    if (normalizedSearch === '') return audit
    return audit.filter((r) => auditRowMatchesSearch(r, normalizedSearch))
  }, [audit, normalizedSearch])

  const { selectedKey, selectedEntry, isWaiting, pick, step, isHere, goOn } = useInboxSelection({
    route: props.route,
    epoch,
    canRead: canReadMember,
    waiting: entries,
    listed: filter === 'audit' ? null : filteredEntries,
    view: `${requestedFilter} ${normalizedSearch}`,
    linkedKey,
    isLinkInView: requestedFilter === 'all' || requestedFilter === linkedSource,
    openLinked: (entry) => props.onNavigate(entry === null ? ROUTE.workInbox : inboxItemPath(entry.kind, inboxEntryId(entry))),
  })
  const isDeciding = sending.has(selectedKey) || (selectedEntry?.kind === 'keeper_ask' && askProgressOf(selectedEntry.item.askId).sending)
  // Only a list that was read tells that an item left it.
  const isOver = selectedEntry !== null && !isWaiting && !isDeciding && observations[selectedEntry.kind].kind === 'value'
    && (selectedEntry.kind !== 'channel_gate' || gate?.queueError == null)
  const shownEntry = detailVisible && filter !== 'audit' ? selectedEntry : null
  const askOnScreen = shownEntry?.kind === 'keeper_ask' ? shownEntry.item.askId : null
  useEffect(() => {
    if (askOnScreen === null) return
    const owner = { askId: askOnScreen, epoch }
    visibleInboxAsk.value = owner
    return () => { if (visibleInboxAsk.peek() === owner) visibleInboxAsk.value = null }
  }, [askOnScreen, epoch])
  const linkedItemAbsent = Boolean(linkedSource && current[linkedSource] && !selectedEntry)
  // The page keeps saying so through a re-read that is not late: on a phone
  // the detail would otherwise drop back to the list and return each time.
  const showLinkedItemAbsent = Boolean(linkedSource && shown[linkedSource] && !selectedEntry)
  const shownKey = shownEntry?.key ?? null
  const { headingRef, focusNext } = useItemFocus({ epoch, linkedKey, shownKey, isLinkedAbsent: linkedItemAbsent })
  const isToolApprovalSelected = shownEntry?.kind === 'tool_approval' && !isOver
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
  // Evidence on screen can be confirmed while it is read again: the confirmation names its request and run.
  const canConfirmGoal = goalConfEvidence !== null && selectedGoalRead?.kind !== 'failed'

  const loadGoalConf = useCallback(async (goalId: string) => {
    if (!canAccessAdmin(authSession.peek()) || !isEpochCurrent(epoch)) return
    goalConfAbortRef.current?.abort()
    const controller = new AbortController()
    goalConfAbortRef.current = controller
    const signal = controller.signal
    const owner = { epoch, goalId }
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
  }, [epoch, canDecideAdmin])

  useEffect(() => { setGateRememberRule(false) }, [selectedKey])

  useEffect(() => {
    if (!selectedGoal?.id || isOver || filter === 'audit' || !canDecideAdmin || !isCurrent(goalsObs)) return undefined
    void loadGoalConf(selectedGoal.id)
    return () => goalConfAbortRef.current?.abort()
  }, [selectedGoal?.id, isOver, goalsObs, filter === 'audit', loadGoalConf, canDecideAdmin])

  const isAdminNow = () => canAccessAdmin(authSession.peek())
  const canSend = (about: string | null) => !sending.has(about) && isEpochCurrent(epoch)

  const seen = useRef<string | null>(null)
  useLayoutEffect(() => { seen.current = shownKey }, [shownKey])
  /** Whether the reader has an item on screen, or the Inbox for null, when an answer arrives. */
  const isOnScreen = (key: string | null) => isHere() && (key === null || seen.current === key)
  /** Tells what came of a decision: with its item, or in a toast when the reader does not have that on screen any more. */
  const report = (about: string | null, kind: 'ok' | 'err', message: string) => {
    if (!isOnScreen(kind === 'ok' ? null : about)) pushShellToast(message, kind === 'ok' ? 'success' : 'error')
    else if (kind === 'ok') setDone(message)
    else setFailures((before) => new Map(before).set(about, message))
  }
  const goOnFrom = (key: string) => {
    const went = goOn(key)
    if (went !== null) focusNext(went.next?.key ?? null)
  }

  // A Goal's button comes with its evidence, and a phone's buttons come with the detail.
  const settled = useSettled(`${detailVisible} ${selectedEntry?.key ?? ''} ${goalConfEvidence?.requestId ?? ''}`)
  const decide = (send: () => Promise<void>) => {
    if (settled()) void send()
    else pushShellToast('요청이 방금 바뀌어 누른 것을 받지 않았습니다. 확인하고 다시 누르세요.', 'warning')
  }

  const handleToolApproval = async (item: ToolApprovalWait, decision: 'approve' | 'deny') => {
    const key = `tool:${item.approvalId}`
    if (!item.viewerCanAnswer || !canSend(key)) return
    begin(key)
    const res = await apiMutate<unknown>('POST', '/api/v1/keepers/tool-approval', {
      name: item.keeper,
      tool_call_id: item.toolCallId,
      approval_id: item.approvalId,
      decision,
    }, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
    if (!isEpochCurrent(epoch)) return
    end(key)
    if (!res.ok) {
      report(key, 'err', decisionFailureText(decision === 'approve' ? '승인' : '거부', res.error))
      await loadInbox('manual', ['tool_approval'])
      return
    }
    const receipt = isRecord(res.value) ? res.value : null
    const label = `${item.keeper} / ${item.tool}`
    const isSettled = receipt?.settled === true
    if (isSettled || receipt?.remembered === true) {
      report(key, 'ok', isSettled
        ? `${label} → ${decision === 'approve' ? '승인됨' : '거절됨'}`
        : `${label} · 같은 호출이 재시도될 때 적용할 결정으로 저장했습니다.`)
      markDecided(key)
      goOnFrom(key)
    } else {
      report(key, 'err', `${label} · 결정 접수를 확인하지 못했습니다.`)
    }
    rereadHitlAfterDecision(['approvals'])
    resourceCache.invalidateTopic('tool_approval')
    await loadInbox('manual', ['tool_approval'])
    void refreshPendingHitl()
  }

  const handleGateResolve = async (item: GatePendingItem, decision: 'approve' | 'reject') => {
    const key = `gate:${item.id}`
    if (!isAdminNow() || !canSend(key)) return
    const reason = (rejectReasons[key] ?? '').trim()
    if (decision === 'reject' && reason === '') {
      report(key, 'err', 'Gate 거절(reject) 시 사유를 입력하세요.')
      document.getElementById(GATE_REJECT_REASON_ID)?.focus()
      return
    }
    begin(key)
    const body: Record<string, unknown> = {
      id: item.id,
      decision,
      // The server refuses to remember an answer about text others wrote.
      remember_rule: decision === 'approve' && item.outsideText === null ? gateRememberRule : false,
    }
    if (decision === 'reject') body.reason = reason
    const res = await apiMutate<ResolveGateApprovalResponse>(
      'POST',
      '/api/v1/dashboard/gate/resolve',
      body,
      {
        timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        decode: (raw) => decodeResolveGateApprovalResponse(raw, item.id, decision),
      },
    )
    if (!isEpochCurrent(epoch)) return
    end(key)
    if (!res.ok) {
      report(key, 'err', decisionFailureText(gateDecisionLabel(decision), res.error))
      await loadInbox('manual', ['channel_gate'])
      return
    }
    const auditFailed = res.value.audit_receipts.some((r) => !r.recorded)
    const outcome = `Gate ${item.id} (${heldToolName(item)}) → ${gateDecisionLabel(decision)}됨`
    // The request is decided either way, so what failed is told for the whole Inbox and not on the item it leaves.
    report(null, auditFailed ? 'err' : 'ok', auditFailed ? `${outcome} · 감사 기록 저장 실패` : outcome)
    markDecided(key)
    goOnFrom(key)
    rereadHitlAfterDecision(['gate'])
    await loadInbox('manual', ['channel_gate'])
    void refreshPendingHitl()
  }

  const handleGateRetryAutoJudge = async (item: GatePendingItem) => {
    const key = `gate:${item.id}`
    if (!isAdminNow() || !canSend(key)) return
    if (!isBlockedDisposition(item.disposition) || !item.inputHash || !item.exactAttempt) return
    begin(key)
    try {
      await retryGateAutoJudge(item.id, {
        input_hash: item.inputHash,
        sequence: item.sequence,
        exact_attempt: item.exactAttempt,
        summary_attempt_disposition: item.disposition,
      })
      if (!isEpochCurrent(epoch)) return
      report(key, 'ok', `Gate ${item.id} 판정을 다시 부탁했습니다.`)
      await loadInbox('manual', ['channel_gate'])
    } catch (err) {
      if (!isEpochCurrent(epoch)) return
      report(key, 'err', `판정을 다시 부탁하지 못함: ${err instanceof Error ? err.message : String(err)}`)
    } finally {
      if (isEpochCurrent(epoch)) end(key)
    }
  }

  const handleDeleteApprovalRule = async (rule: KeeperApprovalRule) => {
    if (!isAdminNow() || !canSend(null)) return
    begin(null)
    try {
      const res = await deleteGateApprovalRule(rule.id)
      if (!isEpochCurrent(epoch)) return
      const auditFailed = res.audit.recorded === false
      report(null, auditFailed ? 'err' : 'ok', auditFailed
        ? `승인 규칙 ${rule.id} (${rule.tool_name}) 삭제됨 · 감사 기록 저장 실패`
        : `승인 규칙 ${rule.id} (${rule.tool_name}) 삭제됨`)
      await loadInbox('manual', ['channel_gate'])
    } catch (err) {
      if (!isEpochCurrent(epoch)) return
      report(null, 'err', `승인 규칙 삭제 실패: ${err instanceof Error ? err.message : String(err)}`)
    } finally {
      if (isEpochCurrent(epoch)) end(null)
    }
  }

  const handleSetGateMode = async (
    scope: 'workspace' | 'external',
    nextMode: GateMode,
    prevMode: GateMode,
    selectEl?: HTMLSelectElement,
  ) => {
    if (!isAdminNow() || !canSend(null)) {
      if (selectEl) selectEl.value = prevMode
      return
    }
    setPendingAlwaysAllow(null)
    begin(null)
    try {
      const res = scope === 'workspace'
        ? await setGateMode(nextMode)
        : await setExternalGateMode(nextMode)
      if (!isEpochCurrent(epoch)) return
      const label = scope === 'workspace' ? '작업 공간' : '외부 서비스'
      if (res.recovery_status === 'failed' || res.recovery_status === 'partial') {
        const detail = res.recovery_error ? ` (${res.recovery_error})` : ''
        report(null, 'err', `${label} Gate 모드: ${gateModeLabel(nextMode)} · 대기 건 복구 ${res.recovery_status}${detail}`)
      } else {
        report(null, 'ok', `${label} Gate 모드: ${gateModeLabel(nextMode)}`)
      }
      await loadInbox('manual', ['channel_gate'])
    } catch (err) {
      if (selectEl) selectEl.value = prevMode
      if (!isEpochCurrent(epoch)) return
      report(null, 'err', `Gate 모드 변경 실패: ${err instanceof Error ? err.message : String(err)}`)
    } finally {
      if (isEpochCurrent(epoch)) end(null)
    }
  }

  const handleAnswerAsk = async (ask: KeeperAskItem) => {
    const key = `ask:${ask.askId}`
    clearNews(key)
    await sendPutDown(ask, (outcome, keep) => {
      keep()
      if (outcome.kind === 'recorded') {
        report(key, 'ok', `${ask.keeper} 질문(${ask.askId})에 답변을 기록했습니다.`)
        goOnFrom(key)
      } else if (!isOnScreen(key)) {
        // The form tells a refusal itself.
        toastOutcome(ask, outcome)
      }
    })
    await loadInbox('manual', ['keeper_ask'])
  }

  const handleConfirmGoal = async (ev: GoalConfirmationEvidence) => {
    const key = `goal:${ev.goalId}`
    if (!isAdminNow() || !canSend(key) || !canConfirmGoal) return
    begin(key)
    const res = await apiMutate<unknown>('POST', '/api/v1/goals/confirmation', {
      goal_id: ev.goalId,
      criterion_revision: ev.criterionRevision,
      request_id: ev.requestId,
      verification_run_id: ev.verificationRunId,
      expected_workspace: ev.workspace,
      expected_operator_id: ev.inspectionOperatorId,
      expected_runtime_instance_id: ev.runtimeInstanceId,
    }, { timeoutMs: DEFAULT_POST_TIMEOUT_MS })
    if (!isEpochCurrent(epoch)) return
    end(key)
    if (!res.ok) {
      report(key, 'err', decisionFailureText('목표 완료 확정', res.error))
      await loadInbox('manual', ['goal_confirmation'])
      return
    }
    report(key, 'ok', `목표 ${ev.goalId} 완료 확정됨`)
    markDecided(key)
    goOnFrom(key)
    rereadHitlAfterDecision(['planning'])
    resourceCache.invalidateTopic('goals')
    await loadInbox('manual', ['goal_confirmation'])
    void refreshPendingHitl()
  }

  const auditColumns = useMemo<readonly DataTableColumn<GateResolvedAuditRow>[]>(() => [
    {
      id: 'resolvedAt',
      header: '시각',
      accessor: (r) => formatRelativeTime(r.resolvedAt),
      sortValue: (r) => r.resolvedAt,
      sortable: true,
    },
    { id: 'keeper', header: 'Keeper', cell: (r) => html`<${KeeperBadge} id=${r.keeper} />` },
    { id: 'tool', header: '도구', accessor: (r) => r.toolName },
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
  const actionDisabled = isDeciding || (selectedEntry !== null && (!canDecideInboxEntry(selectedEntry, session) || !shown[selectedEntry.kind]))
  const chips: readonly { id: InboxFilter; label: string; count: number; ready: boolean }[] = [
    { id: 'all', label: '전체 대기', count: entries.length, ready: allShown },
    { id: 'tool_approval', label: '도구 승인', count: countOf('tool_approval'), ready: shown.tool_approval },
    { id: 'keeper_ask', label: 'Keeper 질문', count: countOf('keeper_ask'), ready: shown.keeper_ask },
    ...(operator ? [{ id: 'addon_ask' as const, label: 'Add-on 질문', count: countOf('addon_ask'), ready: shown.addon_ask }] : []),
    { id: 'channel_gate', label: '채널 게이트', count: countOf('channel_gate'), ready: shown.channel_gate },
    { id: 'goal_confirmation', label: '목표 확정', count: countOf('goal_confirmation'), ready: shown.goal_confirmation },
    { id: 'schedule_failure', label: '예약 실패', count: countOf('schedule_failure'), ready: shown.schedule_failure },
    { id: 'audit', label: '24시간 결정', count: audit.length, ready: shown.audit && !gate?.auditPartial },
  ]
  const areGateSettingsSending = sending.has(null)
  const decisionPill = isDeciding || areGateSettingsSending
    ? html`<span className="wk-status-pill wk-status-pill--info" role="status" title="결정 응답을 기다리는 중…"><${InlineSpinner} /><span className="wk-status-pill-text">결정 응답을 기다리는 중…</span></span>`
    : done !== null
      ? html`<span className="wk-status-pill wk-status-pill--ok" role="status" title=${done}><span className="wk-status-pill-text">${done}</span></span>`
      : null
  const failureOf = (about: string | null) => failures.has(about)
    && html`<div className="wk-notice wk-notice--err" role="alert">${failures.get(about)}</div>`

  const mobile = isMobileViewport.value
  const filterCountLabel = filter === 'audit'
    ? `${filteredAudit.length} / ${audit.length}`
    : `${filteredEntries.length} / ${baseEntries.length}`

  const searchField = html`
    <input
      type="search"
      data-shortcut-search="true"
      data-testid="inbox-search"
      className="wk-input wk-filter-search"
      aria-label=${`${resolveCopy(NAV_SUBTAB_COPY.inbox)} 찾기`}
      placeholder="찾기"
      title="Keeper, 도구, 질문, 목표, 사유에서 찾습니다"
      value=${searchQuery}
      onInput=${(e: SyntheticEvent) => setSearchQuery((e.currentTarget as HTMLInputElement).value)}
      onKeyDown=${handleSearchKeyDown}
    />
    ${normalizedSearch !== '' && html`
      <span className="mono tnum" data-testid="inbox-filter-count" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', whiteSpace: 'nowrap' }}>
        ${filterCountLabel}
      </span>
    `}
  `
  const chipsBar = html`
    <div className="wk-toolbar">
      <div className="wk-chips" role="group" aria-label=${`${resolveCopy(NAV_SUBTAB_COPY.inbox)} 거르기`}>
        ${chips.map((chip) => html`
          <button key=${chip.id} type="button" className="wk-chip" aria-pressed=${filter === chip.id} onClick=${() => { leaveLinkedItem(); setFilter(chip.id) }}>
            ${chip.label} <span className="wk-chip-count">${chip.ready ? chip.count : '—'}</span>
          </button>
        `)}
      </div>
      ${(!mobile || decisionPill) && html`<div className="wk-toolbar-end">${decisionPill}${!mobile && searchField}</div>`}
    </div>
    ${mobile && html`<div className="wk-inbox-search-row">${searchField}</div>`}
  `

  const accessNotice = !canReadMember
    ? html`<div className="wk-notice wk-notice--info" data-testid="inbox-member-locked" role="status">작업 공간 구성원만 승인과 질문을 볼 수 있습니다.</div>`
    : selectedEntry !== null && !canDecideInboxEntry(selectedEntry, session)
      ? html`<div className="wk-notice wk-notice--info" data-testid="inbox-answer-locked" role="status">${selectedEntry.kind === 'tool_approval' || selectedEntry.kind === 'keeper_ask' ? KEEPER_ANSWER_LOCKED : ADMIN_DECISION_LOCKED}</div>`
      : null

  useEffect(() => {
    if (filter === 'audit') return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
      if (isEditableTarget(event.target)) return
      if (document.querySelector('[role="dialog"][aria-modal="true"]')) return
      if (filteredEntries.length === 0) return

      const inList = event.target instanceof Element && Boolean(event.target.closest('.vlist'))
      if (event.code === 'KeyJ' || (!inList && event.key === 'ArrowDown')) {
        event.preventDefault()
        step(1)
        return
      }
      if (event.code === 'KeyK' || (!inList && event.key === 'ArrowUp')) {
        event.preventDefault()
        step(-1)
        return
      }
      if (event.key === 'Home') {
        event.preventDefault()
        const first = filteredEntries[0]
        if (first) pick(first)
        return
      }
      if (event.key === 'End') {
        event.preventDefault()
        const last = filteredEntries[filteredEntries.length - 1]
        if (last) pick(last)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  })

  if (filter === 'audit') {
    return html`
      <div ref=${inboxRootRef} className="wk-scroll-body">
        ${chipsBar}
        ${failureOf(null)}
        <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.inbox)} · 24시간 결정</h1>
        ${gate?.auditPartial && html`
          <div className="wk-notice wk-notice--warn" role="note">조회 범위 제한으로 최근 24시간의 결정 이력이 일부만 표시됩니다.</div>
        `}
        ${(shown.audit || audit.length > 0) && html`
          <${DataTable}
            data=${filteredAudit}
            columns=${auditColumns}
            initialSort=${{ id: 'resolvedAt', desc: true }}
            getRowId=${(r: GateResolvedAuditRow) => `${r.id}-${r.resolvedAt}`}
            caption="최근 24시간 HITL 결정 감사 로그"
            emptyLabel=${normalizedSearch !== '' && audit.length > 0
              ? '검색 조건에 맞는 결정 기록이 없습니다.'
              : gate?.auditPartial ? '조회된 범위에 결정 기록이 없습니다.' : '최근 24시간 내 처리된 결정 기록이 없습니다.'}
          />
        `}
        ${canReadMember && html`
          <${ReadState}
            reads=${[{ label: '채널 Gate 결정 이력', observation: gateObs, late: lateReads.channel_gate, problem: gate?.auditError }]}
            onReread=${() => loadInbox('manual', ['channel_gate'])}
          />
        `}
      </div>
    `
  }

  const shownSources = filter === 'all' ? availableSources : [filter]
  // A viewer who may not read the Inbox has no read out.
  const reads = canReadMember
    ? shownSources.map((source): ListRead => ({
        label: inboxReads[source].label,
        observation: observations[source],
        late: lateReads[source],
        problem: source === 'channel_gate' ? gate?.queueError : null,
      }))
    : []
  const readState = html`<${ReadState} reads=${reads} onReread=${() => loadInbox('manual', shownSources)} />`
  const masterPane = html`
    <div className="wk-pane-col">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.inbox)} (${filterShown ? filteredEntries.length : '—'})</h1>
      <${VirtualList}
        scrollParent=${mobile}
        items=${filteredEntries}
        estimateSize=${76}
        height="100%"
        ariaLabel="통합 HITL 대기열"
        keyboardNavigation=${true}
        getItemKey=${(e: InboxEntry) => e.key}
        selectedKey=${selectedKey}
        empty=${filterShown && html`<div className="wk-detail-pad"><span className="dtable-absent">${normalizedSearch !== '' && baseEntries.length > 0
          ? '검색 조건에 맞는 항목이 없습니다.'
          : '처리가 필요한 항목이 없습니다.'}</span></div>`}
        renderItem=${(entry: InboxEntry) => {
          const { badgeLabel, title, keeper } = inboxSummary(entry)
          return html`
            <button
              type="button"
              className="wk-row-btn"
              data-opens-detail
              data-selected=${selectedKey === entry.key ? 'true' : 'false'}
              onClick=${() => pick(entry)}
            >
              <div className="wk-row-top">
                <span className="wk-row-title">${title}</span>
                <span className=${`wk-badge ${entry.kind === 'schedule_failure' ? 'wk-badge--err' : 'wk-badge--warn'}`}>${badgeLabel}</span>
              </div>
              <div className="wk-row-meta">
                ${entry.kind === 'addon_ask' ? entry.item.declaration_id : html`<${KeeperBadge} id=${keeper} />`}
                <${QueueWait} entry=${entry} />
              </div>
            </button>
          `
        }}
      />
      ${readState}
    </div>
  `

  const detailPane = selectedEntry
    ? html`
        <div className="wk-detail-pad" data-answering=${selectedEntry.kind === 'keeper_ask' || undefined}>
          ${isMobileViewport.value && decisionPill}
          ${isOver && html`
            <div className="wk-notice wk-over" role="status" data-testid="inbox-over">${overText(selectedEntry, audit)}</div>
          `}
          ${selectedEntry.kind === 'tool_approval' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--warn">도구 승인</span>
                <h2 ref=${headingRef} tabIndex=${-1} className="wk-heading">${selectedEntry.item.tool}</h2>
              </div>
              <${KeeperBadge} id=${selectedEntry.item.keeper} variant="persona" portrait=${true} />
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
            ${failureOf(selectedEntry.key)}
            ${!isOver && html`<${TargetLockedAction}
              target=${{
                workspaceId: wsId,
                keeper: selectedEntry.item.keeper,
                requestId: selectedEntry.item.approvalId,
                revision: selectedEntry.item.revision,
              }}
              lockedEpoch=${epoch}
              onRefresh=${() => void loadInbox('manual', ['tool_approval'])}
            >
              <button type="button" className="wk-btn-ok" disabled=${actionDisabled} onKeyDown=${preventRepeatedEnter} onClick=${() => decide(() => handleToolApproval(selectedEntry.item, 'approve'))}>
                승인
              </button>
              <button type="button" className="wk-btn-danger" disabled=${actionDisabled} onKeyDown=${preventRepeatedEnter} onClick=${() => decide(() => handleToolApproval(selectedEntry.item, 'deny'))}>
                거절
              </button>
            <//>`}
          `}

          ${operator && selectedEntry.kind === 'addon_ask' && html`
            <${StudyInvite} ask=${selectedEntry.item} headingRef=${headingRef} disabled=${actionDisabled || isOver || !current.addon_ask} />
          `}
          ${selectedEntry.kind === 'keeper_ask' && html`
            <${InboxAsk}
              key=${selectedEntry.key}
              ask=${selectedEntry.item}
              headingRef=${headingRef}
              epoch=${epoch}
              isOver=${isOver}
              canAnswer=${canDecideInboxEntry(selectedEntry, session)}
              onSend=${() => decide(() => handleAnswerAsk(selectedEntry.item))}
              onRefresh=${() => void loadInbox('manual', ['keeper_ask'])}
            />
          `}

          ${selectedEntry.kind === 'channel_gate' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--warn">채널 Gate · ${gateRowPhase(selectedEntry.item).label}</span>
                <h2 ref=${headingRef} tabIndex=${-1} className="wk-heading">${heldToolName(selectedEntry.item)}</h2>
              </div>
              <${KeeperBadge} id=${selectedEntry.item.keeper} variant="persona" portrait=${true} />
            </div>
            <div className="wk-kv-grid">
              ${selectedEntry.item.outsideText && html`
                ${selectedEntry.item.outsideText.effect && html`
                  <div className="wk-kv">
                    <span className="wk-kv-k">하려는 일</span>
                    <span className="wk-kv-v">${approvalRuleLabel(selectedEntry.item.outsideText.effect)}</span>
                  </div>
                `}
                ${selectedEntry.item.outsideText.sources.length > 0 && html`
                  <div className="wk-kv">
                    <span className="wk-kv-k">이 대화에서 읽은 글</span>
                    <span className="wk-kv-v">${selectedEntry.item.outsideText.sources.join(' · ')}</span>
                  </div>
                `}
              `}
              <div className="wk-kv">
                <span className="wk-kv-k">상태</span>
                <span className="wk-kv-v">${gateRowPhase(selectedEntry.item).detail}</span>
              </div>
            </div>
            ${selectedEntry.item.cableHandover && html`
              <div className="wk-notice wk-notice--info" data-testid="inbox-gate-cable-handover">
                ${cableHandoverText(selectedEntry.item.cableHandover)}
                ${selectedEntry.item.cableHandover.kind === 'judge_asks' && html`
                  <${MarkdownContent} text=${selectedEntry.item.cableHandover.note} />
                `}
              </div>
            `}
            ${personAnswersDespiteMode(selectedEntry.item, gate?.gateMode ?? null) && html`
              <div className="wk-notice wk-notice--info" data-testid="inbox-gate-person-only">
                자동 승인을 켜 두어도 이 요청은 사람이 답합니다. 다음 가운데 하나일 때 그렇습니다.
                <ul className="wk-notice-cases">
                  ${PERSON_ONLY_CASES.map((text) => html`<li key=${text}>${text}</li>`)}
                </ul>
              </div>
            `}
            <details className="ap-disclosure">
              <summary className="ap-disclosure-trigger">
                <span>판정 세부 정보</span>
              </summary>
              <div className="ap-disclosure-body">
                <div className="wk-kv-grid">
                  <div className="wk-kv">
                    <span className="wk-kv-k">자동 판정</span>
                    <span className="wk-kv-v mono">${gateDispositionText(selectedEntry.item.disposition)}</span>
                  </div>
                  <div className="wk-kv">
                    <span className="wk-kv-k">판정 모델</span>
                    <span className="wk-kv-v mono">${gate?.judgeLane ? judgeModelText(gate.judgeLane) : '읽지 못했습니다'}</span>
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
            ${selectedEntry.item.input && html`
              <${GateInputPreview} key=${selectedEntry.key}
                input=${selectedEntry.item.input}
                inputMasked=${selectedEntry.item.inputMasked}
                original=${selectedEntry.item.originalInput}
                label="입력 페이로드"
                testId="inbox-gate-input"
              />
            `}
            <div className="wk-field">
              <label htmlFor=${GATE_REJECT_REASON_ID}>거절 사유 (거절 시 필수)</label>
              <input
                id=${GATE_REJECT_REASON_ID}
                type="text"
                className="wk-input"
                readOnly=${isOver}
                value=${rejectReasons[selectedEntry.key] ?? ''}
                onInput=${(e: SyntheticEvent) => {
                  const reason = (e.target as HTMLInputElement).value
                  setRejectReasons((all) => ({ ...all, [selectedEntry.key]: reason }))
                }}
              />
            </div>
            ${!isOver && selectedEntry.item.outsideText === null && html`
              <label className="wk-check-label">
                <input
                  type="checkbox"
                  checked=${gateRememberRule}
                  onChange=${(e: SyntheticEvent) => setGateRememberRule((e.target as HTMLInputElement).checked)}
                />
                동일 요청 규칙 기억하기
              </label>
            `}
            ${failureOf(selectedEntry.key)}
            ${!isOver && html`
              <${TargetLockedAction}
                target=${{
                  workspaceId: wsId,
                  keeper: selectedEntry.item.keeper,
                  requestId: selectedEntry.item.id,
                  revision: selectedEntry.item.sequence,
                }}
                lockedEpoch=${epoch}
                onRefresh=${() => void loadInbox('manual', ['channel_gate'])}
              >
                <button type="button" className="wk-btn-ok" disabled=${actionDisabled} onKeyDown=${preventRepeatedEnter} onClick=${() => decide(() => handleGateResolve(selectedEntry.item, 'approve'))}>
                  승인
                </button>
                <button type="button" className="wk-btn-danger" disabled=${actionDisabled} onKeyDown=${preventRepeatedEnter} onClick=${() => decide(() => handleGateResolve(selectedEntry.item, 'reject'))}>
                  거절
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
                      자동 판정 재시도
                    </button>
                  `}
              <//>
            `}
          `}

          ${selectedEntry.kind === 'schedule_failure' && html`
            <div className="wk-section-head">
              <div className="wk-min-w-0">
                <span className="wk-badge wk-badge--err">예약 실패</span>
                <h2 ref=${headingRef} tabIndex=${-1} className="wk-heading">${selectedEntry.item.scheduleId}</h2>
              </div>
              <${KeeperBadge} id="schedule_runner" variant="persona" portrait=${true} />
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
                <span className="wk-badge wk-badge--warn">Goal 완료 확인</span>
                <h2 ref=${headingRef} tabIndex=${-1} className="wk-heading">${selectedEntry.goal.title}</h2>
              </div>
              <div className="wk-pane-status-slot" data-testid="goal-conf-evidence-slot">
                ${goalConfEvidence && !isOver && selectedGoalRead?.kind === 'loading' && html`
                  <span className="wk-status-pill wk-status-pill--info" role="status" title="확인 근거 확인 중…">
                    <${InlineSpinner} size="xs" />
                    <span className="wk-status-pill-text">증거 확인 중…</span>
                  </span>
                `}
                ${goalConfEvidence && selectedGoalRead?.kind === 'failed' && html`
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
            ${!goalConfEvidence && !isOver && selectedGoalRead?.kind === 'loading' && html`
              <div className="wk-notice wk-notice--info" role="status"><${InlineSpinner} /> 확인 근거 불러오는 중…</div>
            `}
            ${selectedGoalRead?.kind === 'failed' && html`
              <div className="wk-notice wk-notice--err" role="alert">${selectedGoalRead.reason}</div>
            `}
            ${goalConfEvidence && html`
              <${MarkdownContent} class="wk-prose" text=${goalConfEvidence.evidence} />
              ${failureOf(selectedEntry.key)}
              ${!isOver && html`<${TargetLockedAction}
                target=${{
                  workspaceId: wsId,
                  keeper: goalConfEvidence.actor,
                  requestId: goalConfEvidence.requestId,
                  revision: goalConfEvidence.criterionRevision,
                }}
                lockedEpoch=${epoch}
                onRefresh=${() => {
                  if (isCurrent(goalsObs)) void loadGoalConf(selectedEntry.goal.id)
                  else void loadInbox('manual', ['goal_confirmation'])
                }}
              >
                <button type="button" className="wk-btn-ok" disabled=${actionDisabled || !canConfirmGoal} onKeyDown=${preventRepeatedEnter} onClick=${() => decide(() => handleConfirmGoal(goalConfEvidence))}>
                  Goal 완료 확정
                </button>
              <//>`}
            `}
          `}
        </div>
      `
    : null

  const gateAdminControls = canDecideAdmin
    && gate
    && (filter === 'channel_gate' || filter === 'all')
    && (gate.gateMode !== null || gate.gateModeError !== null || gate.externalGateMode !== null || gate.externalGateModeError !== null || gate.approvalRules.length > 0 || gate.rulesError !== null)
    ? html`
        <details className="ap-disclosure wk-inset" data-testid="inbox-gate-controls">
          <summary className="ap-disclosure-trigger">
            <span>승인 방식: ${gate.gateMode === null ? '확인 불가' : gateModeLabel(gate.gateMode)} · 외부 서비스: ${gate.externalGateMode === null ? '확인 불가' : gateModeLabel(gate.externalGateMode)} · 저장된 규칙 ${gate.approvalRules.length}</span>
          </summary>
          <div className="ap-disclosure-body">
            ${gate.gateModeError !== null && html`
              <div className="wk-notice wk-notice--err" role="alert">작업 공간 Gate 모드 상태 오류 · ${gate.gateModeError}</div>
            `}
            ${gate.gateMode !== null && html`
              <div className="wk-row-wrap">
                <span className="wk-muted-sm">작업 공간 Gate:</span>
                <select
                  aria-label="작업 공간 Gate 모드"
                  className="wk-select"
                  value=${gate.gateMode}
                  disabled=${areGateSettingsSending}
                  onChange=${(e: SyntheticEvent) => {
                    const sel = e.target as HTMLSelectElement
                    const prev = gate.gateMode
                    const next = normalizeGateModeValue(sel.value)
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
                    <span className="wk-muted-sm">모든 Gate 요청을 자동 허용하시겠습니까?</span>
                    <button
                      type="button"
                      className="wk-btn-danger"
                      disabled=${areGateSettingsSending}
                      onClick=${() => {
                        if (gate.gateMode) void handleSetGateMode('workspace', 'always_allow', gate.gateMode)
                      }}
                    >
                      자동 허용 확인
                    </button>
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${areGateSettingsSending}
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
                  disabled=${areGateSettingsSending}
                  onChange=${(e: SyntheticEvent) => {
                    const sel = e.target as HTMLSelectElement
                    const prev = gate.externalGateMode
                    const next = normalizeGateModeValue(sel.value)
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
                    <span className="wk-muted-sm">외부 Gate 요청을 모두 자동 허용하시겠습니까?</span>
                    <button
                      type="button"
                      className="wk-btn-danger"
                      disabled=${areGateSettingsSending}
                      onClick=${() => {
                        if (gate.externalGateMode) void handleSetGateMode('external', 'always_allow', gate.externalGateMode)
                      }}
                    >
                      자동 허용 확인
                    </button>
                    <button
                      type="button"
                      className="btn-ghost"
                      disabled=${areGateSettingsSending}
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
                        disabled=${areGateSettingsSending}
                        onClick=${() => void handleDeleteApprovalRule(rule)}
                      >
                        규칙 삭제
                      </button>
                    <//>
                  </div>
                `)}
              </div>
            `}
            <div><${SettingsLink} page="access" className="btn-ghost" /></div>
          </div>
        </details>
      `
    : null

  return html`
    <div ref=${inboxRootRef} className="wk-inbox-shell">
      ${chipsBar}
      ${accessNotice}
      ${failureOf(null)}
      ${gateAdminControls}
      <div className="wk-pane-grow">
        <${MasterDetail}
          splitId="work-inbox"
          master=${masterPane}
          detail=${linkedSource && showLinkedItemAbsent ? html`<${LinkedItemAbsent} kind=${linkedItemKind[linkedSource]} id=${props.entityId!} class="wk-notice wk-notice--warn wk-inset" />` : detailPane}
          hasSelection=${selectedEntry !== null || showLinkedItemAbsent}
          selectionKey=${selectedKey}
          linkedKey=${linkedKey}
          showMasterOnUnlink=${true}
          onReturnToList=${leaveLinkedItem}
          onDetailVisibilityChange=${setDetailVisible}
          masterLabel="HITL 대기열"
          detailLabel="HITL 승인 상세"
          emptyDetail=${html`<div className="wk-detail-pad"><span className="dtable-absent">처리할 항목을 선택하세요.</span></div>`}
        />
      </div>
    </div>
  `
}
