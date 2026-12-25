/**
 * Typed mappers from Relay-generated GraphQL planning unions/enums into Work
 * domain types (`GoalItem`, `GoalPhase`, `GoalStoreUnavailable`).
 *
 * Notice zero `unknown` / hand JSON decoding: every field shape is statically
 * checked by `relay-compiler` against `schema.graphql`.
 */

import { graphql, readInlineData } from 'relay-runtime'
import type { GoalsTabCoreGoal_goal$key } from '../../__generated__/GoalsTabCoreGoal_goal.graphql'
import type { GoalsTabCriterion_criterion$key } from '../../__generated__/GoalsTabCriterion_criterion.graphql'
import type { GoalsTabMeasure_measure$key } from '../../__generated__/GoalsTabMeasure_measure.graphql'
import type { GoalsTabProofVerdict_verdict$key } from '../../__generated__/GoalsTabProofVerdict_verdict.graphql'
import { GoalSourceUnavailableError, GoalStoreEnvelopeError } from '../../api/dashboard-goals'
import { goalMeasureText, type GoalMeasure } from '../../api/goal-measure'
import type {
  GoalConfirmationTiming,
  GoalProof,
  GoalProofCompletion,
  GoalProofCriterion,
} from '../../types/core'
import type {
  GoalStoreMirrorStatus,
  GoalStoreResetStep,
  GoalStoreUnavailable,
  GoalStoreUnavailableReason,
} from '../../types/goal-store-unavailable'
import type {
  GoalActivity,
  GoalActivitySource,
  GoalCriterionVerdict,
  GoalItem,
  GoalLinkedTaskRef,
  GoalPhase,
  GoalResumablePhase,
  TaskStatus,
} from './types'

export interface RelayUnavailableShape {
  readonly reason: string
  readonly field: string | null | undefined
  readonly file: string
  readonly mirror: {
    readonly status: string
    readonly goalCount: number | null | undefined
  }
  readonly resetStep: string
}

export function mapRelayPhaseKind(kind: string): GoalPhase {
  switch (kind) {
    case 'EXECUTING':
      return 'Executing'
    case 'VERIFYING':
      return 'Verifying'
    case 'AWAITING_CONFIRMATION':
      return 'Awaiting_confirmation'
    case 'COMPLETED':
      return 'Completed'
    case 'DROPPED':
      return 'Dropped'
    case 'PAUSED':
      return 'Paused'
    case 'BLOCKED':
      return 'Blocked'
    default:
      throw new Error(`알 수 없는 GoalPhaseKind 값: ${kind}`)
  }
}

export function mapRelayResumablePhase(kind: string | null | undefined): GoalResumablePhase | null {
  if (kind == null) return null
  switch (kind) {
    case 'EXECUTING':
      return 'Executing'
    case 'VERIFYING':
      return 'Verifying'
    case 'AWAITING_CONFIRMATION':
      return 'Awaiting_confirmation'
    default:
      throw new Error(`알 수 없는 GoalResumablePhase 값: ${kind}`)
  }
}

function mapUnavailableReason(raw: string): GoalStoreUnavailableReason {
  switch (raw) {
    case 'MISSING_AFTER_INIT':
      return 'missing_after_init'
    case 'UNREADABLE':
      return 'unreadable'
    case 'NONREGULAR':
      return 'nonregular'
    case 'NOT_JSON':
      return 'not_json'
    case 'SCHEMA_REJECTED':
      return 'schema_rejected'
    default:
      throw new GoalStoreEnvelopeError(`unknown reason: ${raw}`)
  }
}

function mapMirrorStatus(raw: string): GoalStoreMirrorStatus {
  switch (raw) {
    case 'MIRROR_ABSENT':
      return 'mirror_absent'
    case 'MIRROR_UNREADABLE':
      return 'mirror_unreadable'
    case 'MIRROR_NONREGULAR':
      return 'mirror_nonregular'
    case 'MIRROR_DECODES':
      return 'mirror_decodes'
    case 'MIRROR_REJECTED':
      return 'mirror_rejected'
    default:
      throw new GoalStoreEnvelopeError(`unknown mirror status: ${raw}`)
  }
}

function mapResetStep(raw: string): GoalStoreResetStep {
  switch (raw) {
    case 'REPAIR_FIELD':
      return 'repair_field'
    case 'RESET_GOAL_STORE':
      return 'reset_goal_store'
    case 'RESTORE_PERMISSION':
      return 'restore_permission'
    case 'INSPECT_PATH':
      return 'inspect_path'
    default:
      throw new GoalStoreEnvelopeError(`unknown resetStep: ${raw}`)
  }
}

export function mapRelayGoalStoreUnavailable(raw: RelayUnavailableShape): GoalStoreUnavailable {
  const reason = mapUnavailableReason(raw.reason)
  const mirrorStatus = mapMirrorStatus(raw.mirror.status)
  const resetStep = mapResetStep(raw.resetStep)
  const file = raw.file.trim()
  if (!file) {
    throw new GoalStoreEnvelopeError('file must be non-empty')
  }
  const field = raw.field ?? null
  if (reason === 'schema_rejected' && field === null) {
    throw new GoalStoreEnvelopeError('schema_rejected requires field')
  }
  if (reason !== 'schema_rejected' && field !== null) {
    throw new GoalStoreEnvelopeError(`${reason} must not carry field`)
  }
  const goalCount = raw.mirror.goalCount ?? null
  if (mirrorStatus === 'mirror_decodes') {
    if (typeof goalCount !== 'number' || !Number.isSafeInteger(goalCount) || goalCount < 0) {
      throw new GoalStoreEnvelopeError('mirror_decodes requires non-negative integer goalCount')
    }
  } else if (goalCount !== null) {
    throw new GoalStoreEnvelopeError(`${mirrorStatus} must not carry goalCount`)
  }
  return {
    kind: 'unavailable',
    reason,
    field,
    file,
    mirror: {
      status: mirrorStatus,
      goalCount,
    },
    resetStep,
  }
}

export function relayGoalStoreUnavailableError(raw: RelayUnavailableShape): GoalSourceUnavailableError {
  return new GoalSourceUnavailableError(mapRelayGoalStoreUnavailable(raw))
}

export type RelayMeasureShape =
  | { readonly __typename: 'GoalCountMeasure'; readonly noun: string; readonly total: number }
  | {
      readonly __typename: 'GoalQuantityMeasure'
      readonly unit: string
      readonly direction: string
      readonly target: number
    }
  | { readonly __typename: 'GoalDoneWhenMeasure'; readonly condition: string }
  | { readonly __typename: string }

function mapRelayMeasure(raw: RelayMeasureShape): GoalMeasure {
  switch (raw.__typename) {
    case 'GoalCountMeasure': {
      const m = raw as { readonly noun: string; readonly total: number }
      return { kind: 'count', noun: m.noun, total: m.total }
    }
    case 'GoalQuantityMeasure': {
      const m = raw as { readonly unit: string; readonly direction: string; readonly target: number }
      if (m.direction !== 'AT_LEAST' && m.direction !== 'AT_MOST') {
        throw new Error(`알 수 없는 GoalMeasureDirection 값: ${m.direction}`)
      }
      return {
        kind: 'quantity',
        unit: m.unit,
        direction: m.direction === 'AT_LEAST' ? 'at_least' : 'at_most',
        target: m.target,
      }
    }
    case 'GoalDoneWhenMeasure': {
      const m = raw as { readonly condition: string }
      return { kind: 'done_when', condition: m.condition }
    }
    default:
      throw new Error(`알 수 없는 GoalMeasure union 값: ${raw.__typename}`)
  }
}

export interface RelayCriterionShape {
  readonly revision: string
  readonly title: string
  readonly measure: RelayMeasureShape
  readonly procedure: string
}

function mapRelayCriterion(raw: RelayCriterionShape): GoalProofCriterion {
  return {
    revision: raw.revision,
    title: raw.title,
    measure: mapRelayMeasure(raw.measure),
    procedure: raw.procedure,
  }
}

export type RelayTimingShape =
  | {
      readonly __typename: 'GoalConfirmationAwaitingTiming'
      readonly creationToProofSeconds: number | null | undefined
      readonly provenAt: string | null | undefined
    }
  | {
      readonly __typename: 'GoalConfirmationCompletedTiming'
      readonly creationToProofSeconds: number | null | undefined
      readonly proofToConfirmationSeconds: number | null | undefined
    }
  | { readonly __typename: string }

function checkedDuration(value: number | null | undefined, field: string): number | null {
  if (value == null) return null
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    throw new Error(`유효하지 않은 timing.${field} 값: ${String(value)}`)
  }
  return value
}

function mapRelayTiming(
  raw: RelayTimingShape | null | undefined,
  expectedStage: 'AWAITING_OPERATOR' | 'CONFIRMED',
): GoalConfirmationTiming | undefined {
  if (!raw) return undefined
  switch (raw.__typename) {
    case 'GoalConfirmationAwaitingTiming': {
      const awaiting = raw as Extract<RelayTimingShape, { readonly __typename: 'GoalConfirmationAwaitingTiming' }>
      if (expectedStage !== 'AWAITING_OPERATOR') {
        throw new Error(`timing 타입 ${raw.__typename}이(가) 완료 상태(${expectedStage})와 일치하지 않습니다.`)
      }
      return {
        stage: 'awaiting_operator',
        creationToProofSeconds: checkedDuration(awaiting.creationToProofSeconds, 'creationToProofSeconds'),
        provenAt: awaiting.provenAt ?? null,
      }
    }
    case 'GoalConfirmationCompletedTiming': {
      const completed = raw as Extract<RelayTimingShape, { readonly __typename: 'GoalConfirmationCompletedTiming' }>
      if (expectedStage !== 'CONFIRMED') {
        throw new Error(`timing 타입 ${raw.__typename}이(가) 완료 상태(${expectedStage})와 일치하지 않습니다.`)
      }
      return {
        stage: 'confirmed',
        creationToProofSeconds: checkedDuration(completed.creationToProofSeconds, 'creationToProofSeconds'),
        proofToConfirmationSeconds: checkedDuration(completed.proofToConfirmationSeconds, 'proofToConfirmationSeconds'),
      }
    }
    default:
      throw new Error(`알 수 없는 timing 타입: ${raw.__typename}`)
  }
}

export interface RelayVerdictShape {
  readonly requestId: string
  readonly criterion: RelayCriterionShape
  readonly verificationRunId: string
  readonly actor: string
  readonly evidence: { readonly reference: string }
  readonly recordedAt: string
}

export type RelayHistoricalCompletionShape =
  | {
      readonly __typename: 'GoalProofPending'
      readonly requestId: string
      readonly requestedAt: string
      readonly criterion: RelayCriterionShape
    }
  | {
      readonly __typename: 'GoalHistoricalProofProven'
      readonly verdict: RelayVerdictShape
    }
  | {
      readonly __typename: 'GoalProofRefuted'
      readonly verdict: RelayVerdictShape
      readonly reason: string | null | undefined
    }
  | {
      readonly __typename: 'GoalHistoricalHumanConfirmed'
      readonly verdict: RelayVerdictShape
      readonly operatorId: string
      readonly confirmedAt: string
    }
  | { readonly __typename: string }

export type RelayCompletionShape =
  | { readonly __typename: 'GoalCompletionIdle'; readonly idle: boolean }
  | {
      readonly __typename: 'GoalStaleCriterion'
      readonly historicalCompletion: RelayHistoricalCompletionShape | null | undefined
    }
  | {
      readonly __typename: 'GoalProofPending'
      readonly requestId: string
      readonly requestedAt: string
      readonly criterion: RelayCriterionShape
    }
  | {
      readonly __typename: 'GoalProofProven'
      readonly verdict: RelayVerdictShape
      readonly timing?: RelayTimingShape | null
    }
  | {
      readonly __typename: 'GoalProofRefuted'
      readonly verdict: RelayVerdictShape
      readonly reason: string | null | undefined
    }
  | {
      readonly __typename: 'GoalHumanConfirmed'
      readonly verdict: RelayVerdictShape
      readonly operatorId: string
      readonly confirmedAt: string
      readonly timing?: RelayTimingShape | null
    }
  | { readonly __typename: string }

function mapHistoricalCompletion(
  raw: RelayHistoricalCompletionShape | RelayCompletionShape,
): Exclude<GoalProofCompletion, { state: 'idle' }> | null {
  const normalized =
    raw.__typename === 'GoalHistoricalProofProven'
      ? { ...raw, __typename: 'GoalProofProven' as const }
      : raw.__typename === 'GoalHistoricalHumanConfirmed'
        ? { ...raw, __typename: 'GoalHumanConfirmed' as const }
        : raw
  switch (normalized.__typename) {
    case 'GoalProofPending': {
      const pending = normalized as Extract<RelayHistoricalCompletionShape, { readonly __typename: 'GoalProofPending' }>
      return {
        state: 'pending',
        criterion: mapRelayCriterion(pending.criterion),
        requestId: pending.requestId,
        requestedAt: pending.requestedAt,
      }
    }
    case 'GoalProofProven': {
      const proven = normalized as Extract<RelayCompletionShape, { readonly __typename: 'GoalProofProven' }>
      return {
        state: 'proven',
        criterion: mapRelayCriterion(proven.verdict.criterion),
        requestId: proven.verdict.requestId,
        runId: proven.verdict.verificationRunId,
        actor: proven.verdict.actor,
        evidence: proven.verdict.evidence.reference,
        recordedAt: proven.verdict.recordedAt,
      }
    }
    case 'GoalHumanConfirmed': {
      const confirmed = normalized as Extract<RelayCompletionShape, { readonly __typename: 'GoalHumanConfirmed' }>
      return {
        state: 'proven',
        criterion: mapRelayCriterion(confirmed.verdict.criterion),
        requestId: confirmed.verdict.requestId,
        runId: confirmed.verdict.verificationRunId,
        actor: confirmed.verdict.actor,
        evidence: confirmed.verdict.evidence.reference,
        recordedAt: confirmed.verdict.recordedAt,
        confirmation: {
          operatorId: confirmed.operatorId,
          confirmedAt: confirmed.confirmedAt,
        },
      }
    }
    case 'GoalProofRefuted': {
      const refuted = normalized as Extract<RelayHistoricalCompletionShape, { readonly __typename: 'GoalProofRefuted' }>
      return {
        state: 'refuted',
        criterion: mapRelayCriterion(refuted.verdict.criterion),
        requestId: refuted.verdict.requestId,
        runId: refuted.verdict.verificationRunId,
        actor: refuted.verdict.actor,
        evidence: refuted.verdict.evidence.reference,
        recordedAt: refuted.verdict.recordedAt,
        reason: refuted.reason ?? null,
      }
    }
    default:
      return null
  }
}

export type RelayVerificationShape =
  | { readonly __typename: 'GoalVerificationLedgerError'; readonly detail: string }
  | {
      readonly __typename: 'GoalVerificationRecord'
      readonly completion: RelayCompletionShape
    }
  | { readonly __typename: string }

function mapRelayVerification(raw: RelayVerificationShape): GoalProof {
  if (raw.__typename === 'GoalVerificationLedgerError') {
    const errRec = raw as { readonly detail: string }
    return { state: 'unreadable', detail: errRec.detail }
  }
  if (raw.__typename !== 'GoalVerificationRecord') {
    return { state: 'unreadable', detail: `알 수 없는 검증 결과 타입: ${raw.__typename}` }
  }
  const rec = raw as { readonly completion: RelayCompletionShape }
  const completion = rec.completion
  if (completion.__typename === 'GoalCompletionIdle') {
    return { state: 'current', completion: { state: 'idle' } }
  }
  if (completion.__typename === 'GoalStaleCriterion') {
    const stale = completion as {
      readonly historicalCompletion: RelayHistoricalCompletionShape | null | undefined
    }
    if (!stale.historicalCompletion) {
      return { state: 'unreadable', detail: '오래된 기준 기록에 이전 검증 판정이 없습니다.' }
    }
    const historical = mapHistoricalCompletion(stale.historicalCompletion)
    if (!historical) {
      return { state: 'unreadable', detail: `알 수 없는 이전 검증 상태: ${stale.historicalCompletion.__typename}` }
    }
    return { state: 'stale', historical }
  }
  const mapped = mapHistoricalCompletion(completion)
  if (!mapped) {
    return { state: 'unreadable', detail: `알 수 없는 검증 완료 상태: ${completion.__typename}` }
  }
  const timing =
    completion.__typename === 'GoalProofProven'
      ? mapRelayTiming((completion as { readonly timing?: RelayTimingShape | null }).timing, 'AWAITING_OPERATOR')
      : completion.__typename === 'GoalHumanConfirmed'
        ? mapRelayTiming((completion as { readonly timing?: RelayTimingShape | null }).timing, 'CONFIRMED')
        : undefined
  return timing ? { state: 'current', completion: mapped, timing } : { state: 'current', completion: mapped }
}

export type RelayCriterionReviewShape =
  | {
      readonly __typename: 'GoalCriterionReviewViable'
      readonly reason: string | null | undefined
    }
  | {
      readonly __typename: 'GoalCriterionReviewNeedsRevision'
      readonly reason: string | null | undefined
    }
  | {
      readonly __typename: 'GoalCriterionReviewUnavailable'
      readonly detail: string | null | undefined
    }
  | {
      readonly __typename: 'GoalCriterionReviewExecutionUnknown'
      readonly detail: string | null | undefined
    }
  | {
      readonly __typename: 'GoalCriterionReviewPending'
      readonly detail: string | null | undefined
    }
  | {
      readonly __typename: 'GoalCriterionReviewDeferred'
      readonly detail: string | null | undefined
    }
  | { readonly __typename: 'GoalCriterionReviewUnchecked'; readonly unchecked?: boolean | null | undefined }
  | { readonly __typename: 'GoalCriterionReviewDispatching'; readonly dispatching?: boolean | null | undefined }
  | { readonly __typename: 'GoalCriterionReviewJudgmentPending'; readonly judgmentPending?: boolean | null | undefined }
  | { readonly __typename: 'GoalCriterionReviewSuperseded'; readonly superseded?: boolean | null | undefined }
  | { readonly __typename: string }

export function mapRelayCriterionVerdict(raw: RelayCriterionReviewShape): GoalCriterionVerdict {
  const trimmed = (value: string | null | undefined): string | null => {
    const text = value?.trim()
    return text ? text : null
  }
  switch (raw.__typename) {
    case 'GoalCriterionReviewViable': {
      const viable = raw as Extract<RelayCriterionReviewShape, { readonly __typename: 'GoalCriterionReviewViable' }>
      return { kind: 'viable', reason: trimmed(viable.reason) ?? '실재성·도달 가능성 확인됨' }
    }
    case 'GoalCriterionReviewNeedsRevision': {
      const needsRevision = raw as Extract<RelayCriterionReviewShape, { readonly __typename: 'GoalCriterionReviewNeedsRevision' }>
      return { kind: 'needs_revision', reason: trimmed(needsRevision.reason) ?? '성공 조건 보완 필요' }
    }
    case 'GoalCriterionReviewUnavailable': {
      const unavailable = raw as Extract<RelayCriterionReviewShape, { readonly __typename: 'GoalCriterionReviewUnavailable' }>
      return { kind: 'unavailable', detail: trimmed(unavailable.detail) ?? '심사 상태 관측 불가' }
    }
    case 'GoalCriterionReviewExecutionUnknown': {
      const unknown = raw as Extract<RelayCriterionReviewShape, { readonly __typename: 'GoalCriterionReviewExecutionUnknown' }>
      return { kind: 'unavailable', detail: trimmed(unknown.detail) ?? '심사 상태 관측 불가' }
    }
    case 'GoalCriterionReviewPending': {
      const pending = raw as Extract<RelayCriterionReviewShape, { readonly __typename: 'GoalCriterionReviewPending' }>
      return { kind: 'pending', state: 'pending', detail: trimmed(pending.detail) }
    }
    case 'GoalCriterionReviewDeferred': {
      const deferred = raw as Extract<RelayCriterionReviewShape, { readonly __typename: 'GoalCriterionReviewDeferred' }>
      return { kind: 'pending', state: 'deferred', detail: trimmed(deferred.detail) }
    }
    case 'GoalCriterionReviewDispatching':
      return { kind: 'pending', state: 'execution_pending', detail: null }
    case 'GoalCriterionReviewJudgmentPending':
      return { kind: 'pending', state: 'judgment_pending', detail: null }
    case 'GoalCriterionReviewUnchecked':
      return { kind: 'pending', state: 'unchecked', detail: null }
    case 'GoalCriterionReviewSuperseded':
      return { kind: 'pending', state: 'superseded', detail: null }
    default:
      return { kind: 'unavailable', detail: `알 수 없는 기준 검토 상태: ${raw.__typename}` }
  }
}

export interface RelayGoalFullShape {
  readonly goalId: string
  readonly criterionRevision: string
  readonly title: string
  readonly measure: RelayMeasureShape
  readonly procedure: string
  readonly dueDate: string | null | undefined
  readonly priority: number
  readonly phase: {
    readonly kind: string
    readonly resumePhase: string | null | undefined
  }
  readonly lastReviewNote: string | null | undefined
  readonly createdAt: string
  readonly updatedAt: string
  readonly criterionReview: RelayCriterionReviewShape
  readonly verification: RelayVerificationShape
}

export function mapRelayGoalToItem(row: RelayGoalFullShape): GoalItem {
  const measure = mapRelayMeasure(row.measure)
  const phase = mapRelayPhaseKind(row.phase.kind)
  const resumePhase = mapRelayResumablePhase(row.phase.resumePhase)
  if (phase === 'Paused' || phase === 'Blocked') {
    if (resumePhase === null) {
      throw new Error(`${phase} 상태의 Goal에는 유효한 resumePhase가 필요합니다.`)
    }
  } else if (resumePhase !== null) {
    throw new Error(`${phase} 상태의 Goal에는 resumePhase가 없어야 합니다.`)
  }
  return {
    id: row.goalId,
    title: row.title,
    phase,
    resumePhase,
    priority: row.priority,
    measure,
    measureText: goalMeasureText(measure),
    procedure: row.procedure,
    dueDate: row.dueDate ?? null,
    criterionRevision: row.criterionRevision,
    criterionVerdict: mapRelayCriterionVerdict(row.criterionReview),
    lastReviewNote: row.lastReviewNote ?? null,
    verification: mapRelayVerification(row.verification),
    linkedTaskCount: { kind: 'absent' },
    linkedTasks: [],
    pendingApprovalCount: null,
    activity: { kind: 'unknown' },
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
  }
}

export function mapRelayTaskLifecycleTypename(typename: string): TaskStatus {
  switch (typename) {
    case 'TaskTodo':
      return 'Todo'
    case 'TaskClaimed':
      return 'Claimed'
    case 'TaskInProgress':
      return 'InProgress'
    case 'TaskAwaitingVerification':
      return 'AwaitingVerification'
    case 'TaskDone':
      return 'Done'
    case 'TaskCancelled':
      return 'Cancelled'
    default:
      throw new Error(`알 수 없는 Task lifecycle 타입: ${typename}`)
  }
}

function mapRelayGoalActivitySource(raw: string): GoalActivitySource | null {
  switch (raw) {
    case 'TASK':
      return 'task'
    case 'APPROVAL':
      return 'approval'
    case 'RUNTIME':
      return 'runtime'
    case 'GOAL_METADATA':
      return 'goal_metadata'
    case 'MULTIPLE':
      return 'multiple'
    default:
      return null
  }
}

export type RelayGoalActivityShape =
  | {
      readonly __typename: 'GoalActivityObserved'
      readonly source: string
      readonly lastActivityAt: string
      readonly stagnationSeconds: number
    }
  | {
      readonly __typename: 'GoalActivityUnavailable'
      readonly unavailable: boolean
      readonly detail?: string | null | undefined
    }
  | { readonly __typename: string }

export function mapRelayGoalActivity(raw: RelayGoalActivityShape): GoalActivity {
  if (raw.__typename === 'GoalActivityUnavailable') {
    const detail = (raw as { readonly detail?: string | null | undefined }).detail
    return { kind: 'unavailable', detail: detail ?? null }
  }
  if (raw.__typename === 'GoalActivityObserved') {
    const obs = raw as {
      readonly source: string
      readonly lastActivityAt: string
      readonly stagnationSeconds: number
    }
    const source = mapRelayGoalActivitySource(obs.source)
    if (
      source === null
      || !Number.isSafeInteger(obs.stagnationSeconds)
      || obs.stagnationSeconds < 0
    ) {
      return { kind: 'unknown' }
    }
    const trimmedAt = obs.lastActivityAt.trim()
    return {
      kind: 'observed',
      source,
      lastActivityAt: trimmedAt.length > 0 ? trimmedAt : null,
      stagnationSeconds: obs.stagnationSeconds,
    }
  }
  return { kind: 'unknown' }
}

export interface RelayGoalTaskShape {
  readonly taskId: string
  readonly title: string
  readonly priority: number
  readonly lifecycle: {
    readonly __typename: string
    readonly assigneeName?: string | null | undefined
  }
}

export interface RelayGoalWorkFieldsShape {
  readonly linkedTaskSummary: { readonly total: number }
  readonly tasks: readonly RelayGoalTaskShape[]
  readonly pendingApprovalCount: number
  readonly activity: RelayGoalActivityShape
}

export function mapRelayWorkGoalToItem(
  core: RelayGoalFullShape,
  work: RelayGoalWorkFieldsShape,
): GoalItem {
  const base = mapRelayGoalToItem(core)
  const linkedTasks: GoalLinkedTaskRef[] = work.tasks.map((t) => ({
    id: t.taskId,
    title: t.title,
    status: mapRelayTaskLifecycleTypename(t.lifecycle.__typename),
    assignee:
      t.lifecycle.assigneeName && t.lifecycle.assigneeName.trim().length > 0
        ? t.lifecycle.assigneeName.trim()
        : null,
    priority: t.priority,
  }))
  const pendingApprovalCount =
    Number.isSafeInteger(work.pendingApprovalCount) && work.pendingApprovalCount >= 0
      ? work.pendingApprovalCount
      : null
  const linkedTaskTotal = work.linkedTaskSummary.total
  const linkedTaskCount: GoalItem['linkedTaskCount'] =
    Number.isSafeInteger(linkedTaskTotal) && linkedTaskTotal >= 0
      ? {
          kind: 'value',
          data: linkedTaskTotal,
          stale: false,
          updatedAt: Date.now(),
        }
      : { kind: 'absent' }
  return {
    ...base,
    linkedTaskCount,
    linkedTasks,
    pendingApprovalCount,
    activity: mapRelayGoalActivity(work.activity),
  }
}

const goalsTabMeasureFragment = graphql`
  fragment GoalsTabMeasure_measure on GoalMeasure @inline {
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
`

const goalsTabCriterionFragment = graphql`
  fragment GoalsTabCriterion_criterion on GoalCriterion @inline {
    revision
    title
    procedure
    measure {
      ...GoalsTabMeasure_measure
    }
  }
`

const goalsTabProofVerdictFragment = graphql`
  fragment GoalsTabProofVerdict_verdict on GoalProofVerdict @inline {
    requestId
    verificationRunId
    actor
    evidence {
      __typename
      ... on EvidenceArtifact { reference }
      ... on EvidenceBoardPost { reference }
      ... on EvidenceNote { reference }
      ... on EvidenceTask { reference }
      ... on EvidenceUnresolvable { reference }
    }
    recordedAt
    criterion {
      ...GoalsTabCriterion_criterion
    }
  }
`

/**
 * A phase has no id, so the store keeps one for each Goal, and every query that asks for it writes into that one. Each
 * asks for all of it: `kind` alone would leave the `resumePhase` of an earlier answer beside a newer kind, and a Goal
 * that is paused without one, or runs with one, is refused here.
 */
const goalsTabCoreGoalFragment = graphql`
  fragment GoalsTabCoreGoal_goal on Goal @inline {
    goalId
    criterionRevision
    title
    measure {
      ...GoalsTabMeasure_measure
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
              ...GoalsTabCriterion_criterion
            }
          }
          ... on GoalProofProven {
            verdict {
              ...GoalsTabProofVerdict_verdict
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
              ...GoalsTabProofVerdict_verdict
            }
          }
          ... on GoalHumanConfirmed {
            operatorId
            confirmedAt
            verdict {
              ...GoalsTabProofVerdict_verdict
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
                  ...GoalsTabCriterion_criterion
                }
              }
              ... on GoalHistoricalProofProven {
                verdict {
                  ...GoalsTabProofVerdict_verdict
                }
              }
              ... on GoalProofRefuted {
                reason
                verdict {
                  ...GoalsTabProofVerdict_verdict
                }
              }
              ... on GoalHistoricalHumanConfirmed {
                operatorId
                confirmedAt
                verdict {
                  ...GoalsTabProofVerdict_verdict
                }
              }
            }
          }
        }
      }
    }
  }
`

function readInlineMeasure(ref: GoalsTabMeasure_measure$key): RelayMeasureShape {
  return readInlineData<GoalsTabMeasure_measure$key>(goalsTabMeasureFragment, ref)
}

/** A Goal's measure in words. */
export function readGoalMeasureText(ref: GoalsTabMeasure_measure$key): string {
  return goalMeasureText(mapRelayMeasure(readInlineMeasure(ref)))
}

function readInlineCriterion(ref: GoalsTabCriterion_criterion$key): RelayCriterionShape {
  const criterion = readInlineData<GoalsTabCriterion_criterion$key>(goalsTabCriterionFragment, ref)
  return {
    revision: criterion.revision,
    title: criterion.title,
    procedure: criterion.procedure,
    measure: readInlineMeasure(criterion.measure),
  }
}

function readInlineVerdict(ref: GoalsTabProofVerdict_verdict$key): RelayVerdictShape {
  const verdict = readInlineData<GoalsTabProofVerdict_verdict$key>(goalsTabProofVerdictFragment, ref)
  const { evidence } = verdict
  if (!('reference' in evidence)) {
    throw new Error(`알 수 없는 증거 참조 타입입니다: ${evidence.__typename}`)
  }
  return {
    requestId: verdict.requestId,
    verificationRunId: verdict.verificationRunId,
    actor: verdict.actor,
    evidence: { reference: evidence.reference },
    recordedAt: verdict.recordedAt,
    criterion: readInlineCriterion(verdict.criterion),
  }
}

export function readGoalsTabCoreGoal(ref: GoalsTabCoreGoal_goal$key): RelayGoalFullShape {
  const row = readInlineData<GoalsTabCoreGoal_goal$key>(goalsTabCoreGoalFragment, ref)
  const verification: RelayVerificationShape = (() => {
    if (row.verification.__typename !== 'GoalVerificationRecord') {
      return row.verification
    }
    const completion = row.verification.completion
    const mappedCompletion: RelayCompletionShape = (() => {
      switch (completion.__typename) {
        case 'GoalCompletionIdle':
          return completion
        case 'GoalProofPending':
          return {
            __typename: 'GoalProofPending',
            requestId: completion.requestId,
            requestedAt: completion.requestedAt,
            criterion: readInlineCriterion(completion.criterion),
          }
        case 'GoalProofProven':
          return {
            __typename: 'GoalProofProven',
            verdict: readInlineVerdict(completion.verdict),
            timing: completion.timing,
          }
        case 'GoalProofRefuted':
          return {
            __typename: 'GoalProofRefuted',
            reason: completion.reason,
            verdict: readInlineVerdict(completion.verdict),
          }
        case 'GoalHumanConfirmed':
          return {
            __typename: 'GoalHumanConfirmed',
            operatorId: completion.operatorId,
            confirmedAt: completion.confirmedAt,
            verdict: readInlineVerdict(completion.verdict),
            timing: completion.timing,
          }
        case 'GoalStaleCriterion': {
          const hist = completion.historicalCompletion
          const mappedHistorical: RelayHistoricalCompletionShape | null | undefined = (() => {
            if (hist == null) return hist
            switch (hist.__typename) {
              case 'GoalProofPending':
                return {
                  __typename: 'GoalProofPending',
                  requestId: hist.requestId,
                  requestedAt: hist.requestedAt,
                  criterion: readInlineCriterion(hist.criterion),
                }
              case 'GoalHistoricalProofProven':
                return {
                  __typename: 'GoalHistoricalProofProven',
                  verdict: readInlineVerdict(hist.verdict),
                }
              case 'GoalProofRefuted':
                return {
                  __typename: 'GoalProofRefuted',
                  reason: hist.reason,
                  verdict: readInlineVerdict(hist.verdict),
                }
              case 'GoalHistoricalHumanConfirmed':
                return {
                  __typename: 'GoalHistoricalHumanConfirmed',
                  operatorId: hist.operatorId,
                  confirmedAt: hist.confirmedAt,
                  verdict: readInlineVerdict(hist.verdict),
                }
              default:
                return hist
            }
          })()
          return {
            __typename: 'GoalStaleCriterion',
            historicalCompletion: mappedHistorical,
          }
        }
        default:
          return completion
      }
    })()
    return {
      __typename: 'GoalVerificationRecord',
      completion: mappedCompletion,
    }
  })()

  return {
    goalId: row.goalId,
    criterionRevision: row.criterionRevision,
    title: row.title,
    measure: readInlineMeasure(row.measure),
    procedure: row.procedure,
    dueDate: row.dueDate,
    priority: row.priority,
    phase: row.phase,
    lastReviewNote: row.lastReviewNote,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
    criterionReview: row.criterionReview,
    verification,
  }
}
