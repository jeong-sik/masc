/**
 * Typed mappers from Relay-generated GraphQL planning unions/enums into Work
 * domain types (`GoalItem`, `GoalPhase`, `GoalStoreUnavailable`).
 *
 * Notice zero `unknown` / hand JSON decoding: every field shape is statically
 * checked by `relay-compiler` against `schema.graphql`.
 */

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
import type { GoalCriterionVerdict, GoalItem, GoalPhase, GoalResumablePhase } from './types'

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
  return {
    kind: 'unavailable',
    reason: mapUnavailableReason(raw.reason),
    field: raw.field ?? null,
    file: raw.file,
    mirror: {
      status: mapMirrorStatus(raw.mirror.status),
      goalCount: raw.mirror.goalCount ?? null,
    },
    resetStep: mapResetStep(raw.resetStep),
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

export interface RelayTimingShape {
  readonly stage: string
  readonly creationToProofSeconds: number | null | undefined
  readonly proofToConfirmationSeconds: number | null | undefined
  readonly provenAt: string | null | undefined
}

function mapRelayTiming(raw: RelayTimingShape | null | undefined): GoalConfirmationTiming | undefined {
  if (!raw) return undefined
  if (raw.stage === 'AWAITING_OPERATOR') {
    return {
      stage: 'awaiting_operator',
      creationToProofSeconds: raw.creationToProofSeconds ?? null,
      provenAt: raw.provenAt ?? null,
    }
  }
  if (raw.stage === 'CONFIRMED') {
    return {
      stage: 'confirmed',
      creationToProofSeconds: raw.creationToProofSeconds ?? null,
      proofToConfirmationSeconds: raw.proofToConfirmationSeconds ?? null,
    }
  }
  return undefined
}

export interface RelayVerdictShape {
  readonly requestId: string
  readonly criterion: RelayCriterionShape
  readonly verificationRunId: string
  readonly actor: string
  readonly evidence: string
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
      readonly __typename: 'GoalProofProven'
      readonly verdict: RelayVerdictShape
      readonly timing?: RelayTimingShape | null
    }
  | {
      readonly __typename: 'GoalProofRefuted'
      readonly verdict: RelayVerdictShape
      readonly reason: string
    }
  | {
      readonly __typename: 'GoalHumanConfirmed'
      readonly verdict: RelayVerdictShape
      readonly operatorId: string
      readonly confirmedAt: string
      readonly timing?: RelayTimingShape | null
    }
  | { readonly __typename: string }

export type RelayCompletionShape =
  | { readonly __typename: 'GoalCompletionIdle'; readonly idle: boolean }
  | {
      readonly __typename: 'GoalStaleCriterion'
      readonly historicalCompletion: RelayHistoricalCompletionShape | null | undefined
    }
  | RelayHistoricalCompletionShape

function mapHistoricalCompletion(
  raw: RelayHistoricalCompletionShape,
): Exclude<GoalProofCompletion, { state: 'idle' }> | null {
  switch (raw.__typename) {
    case 'GoalProofPending': {
      const pending = raw as Extract<RelayHistoricalCompletionShape, { readonly __typename: 'GoalProofPending' }>
      return {
        state: 'pending',
        criterion: mapRelayCriterion(pending.criterion),
        requestId: pending.requestId,
        requestedAt: pending.requestedAt,
      }
    }
    case 'GoalProofProven': {
      const proven = raw as Extract<RelayHistoricalCompletionShape, { readonly __typename: 'GoalProofProven' }>
      return {
        state: 'proven',
        criterion: mapRelayCriterion(proven.verdict.criterion),
        requestId: proven.verdict.requestId,
        runId: proven.verdict.verificationRunId,
        actor: proven.verdict.actor,
        evidence: proven.verdict.evidence,
        recordedAt: proven.verdict.recordedAt,
      }
    }
    case 'GoalHumanConfirmed': {
      const confirmed = raw as Extract<RelayHistoricalCompletionShape, { readonly __typename: 'GoalHumanConfirmed' }>
      return {
        state: 'proven',
        criterion: mapRelayCriterion(confirmed.verdict.criterion),
        requestId: confirmed.verdict.requestId,
        runId: confirmed.verdict.verificationRunId,
        actor: confirmed.verdict.actor,
        evidence: confirmed.verdict.evidence,
        recordedAt: confirmed.verdict.recordedAt,
        confirmation: {
          operatorId: confirmed.operatorId,
          confirmedAt: confirmed.confirmedAt,
        },
      }
    }
    case 'GoalProofRefuted': {
      const refuted = raw as Extract<RelayHistoricalCompletionShape, { readonly __typename: 'GoalProofRefuted' }>
      return {
        state: 'refuted',
        criterion: mapRelayCriterion(refuted.verdict.criterion),
        requestId: refuted.verdict.requestId,
        runId: refuted.verdict.verificationRunId,
        actor: refuted.verdict.actor,
        evidence: refuted.verdict.evidence,
        recordedAt: refuted.verdict.recordedAt,
        reason: refuted.reason,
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
      readonly goalId: string
      readonly completion: RelayCompletionShape
    }
  | { readonly __typename: string }

function mapRelayVerification(raw: RelayVerificationShape, expectedGoalId: string): GoalProof {
  if (raw.__typename === 'GoalVerificationLedgerError') {
    const errRec = raw as { readonly detail: string }
    return { state: 'unreadable', detail: errRec.detail }
  }
  if (raw.__typename !== 'GoalVerificationRecord') {
    return { state: 'unreadable', detail: `알 수 없는 검증 결과 타입: ${raw.__typename}` }
  }
  const rec = raw as { readonly goalId: string; readonly completion: RelayCompletionShape }
  if (rec.goalId !== expectedGoalId) {
    return { state: 'unreadable', detail: `검증 기록 goalId(${rec.goalId})가 대상(${expectedGoalId})과 다릅니다.` }
  }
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
  const rawTiming =
    completion.__typename === 'GoalProofProven' || completion.__typename === 'GoalHumanConfirmed'
      ? (completion as { readonly timing?: RelayTimingShape | null }).timing
      : undefined
  const timing = mapRelayTiming(rawTiming)
  return timing ? { state: 'current', completion: mapped, timing } : { state: 'current', completion: mapped }
}

export interface RelayCriterionReviewShape {
  readonly state: string
  readonly reason: string | null | undefined
  readonly detail: string | null | undefined
}

function mapRelayCriterionVerdict(raw: RelayCriterionReviewShape): GoalCriterionVerdict {
  const detail = raw.detail?.trim() || null
  const reason = raw.reason?.trim() || detail
  switch (raw.state) {
    case 'VIABLE':
      return { kind: 'viable', reason: reason ?? '실재성·도달 가능성 확인됨' }
    case 'NEEDS_REVISION':
      return { kind: 'needs_revision', reason: reason ?? '성공 조건 보완 필요' }
    case 'UNAVAILABLE':
    case 'EXECUTION_UNKNOWN':
      return { kind: 'unavailable', detail: reason ?? '심사 상태 관측 불가' }
    case 'DISPATCHING':
      return { kind: 'pending', state: 'execution_pending', detail }
    default:
      return { kind: 'pending', state: raw.state.toLowerCase(), detail }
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
    verification: mapRelayVerification(row.verification, row.goalId),
    linkedTaskCount: { kind: 'absent' },
    linkedTasks: [],
    pendingApprovalCount: null,
    activity: { kind: 'unknown' },
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
  }
}
