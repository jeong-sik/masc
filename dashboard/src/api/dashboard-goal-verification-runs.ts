// Standalone Goal-verifier run projection (Relay GraphQL).
// Backend: lib/goal_verification_run_registry.ml -> lib/graphql_api.ml (Query.goalVerificationRuns)

import { graphql } from 'relay-runtime'
import { fetchRelayQuery, RelayTransportError } from '../core/relay-environment'
import { nonblankGoalId } from '../lib/goal-identity'
import type { GoalProofCriterion } from '../types/core'
import type {
  GoalStoreMirrorStatus,
  GoalStoreResetStep,
  GoalStoreUnavailableReason,
} from '../types/goal-store-unavailable'
import type { AbortableRequestOptions } from './core'
import { isServerBlank, type GoalMeasure } from './goal-measure'
import {
  mapRelayVerificationToolObservation,
  type VerificationToolObservation,
} from './dashboard-verification-runs'
import type {
  DashboardGoalVerificationRunsQuery,
  DashboardGoalVerificationRunsQuery$data,
} from '../__generated__/DashboardGoalVerificationRunsQuery.graphql'

const dashboardGoalVerificationRunsQuery = graphql`
  query DashboardGoalVerificationRunsQuery {
    goalVerificationRuns {
      generatedAt
      rows {
        __typename
        ... on GoalVerificationReviewRun {
          runId
          goalId
          requestId
          criterion {
            revision
            title
            procedure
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
          }
          reviewKind
          authorityActor
          startedAt
          state {
            __typename
            ... on GoalVerificationRunRunning {
              running
            }
            ... on GoalVerificationRunCompleted {
              evaluatorRuntime
              elapsedSeconds
              evaluatedVerdict {
                decision
                reason
              }
              tools {
                toolName
                inputJson
                disposition
                outputExcerpt
                outputTruncated
                durationMs
                finishedAt
              }
              outcome {
                __typename
                ... on GoalVerificationOutcomeReviewed {
                  reviewed
                }
                ... on GoalVerificationOutcomeCommitted {
                  committed
                }
                ... on GoalVerificationOutcomeSuperseded {
                  detail
                }
                ... on GoalVerificationOutcomeDeferred {
                  detail
                }
                ... on GoalVerificationOutcomeRaised {
                  detail
                }
                ... on GoalVerificationOutcomeReviewCancelled {
                  detail
                }
              }
            }
          }
        }
        ... on GoalVerificationScanSkipped {
          runId
          startedAt
          unavailable {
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
    }
  }
`

export type GoalVerificationReviewKind = 'proof'
export type GoalVerificationRunStatus =
  | 'running'
  | 'reviewed'
  | 'committed'
  | 'deferred'
  | 'raised'
  | 'superseded'
  | 'review_cancelled'

// A verifier pass the goal store refused: it reviewed nothing and carries the
// goal_store_unavailable envelope's members.
export interface GoalVerificationScanSkippedRecord {
  runId: string
  startedAt: number
  reason: GoalStoreUnavailableReason
  field: string | null
  file: string
  mirror: { status: GoalStoreMirrorStatus; goalCount: number | null }
  resetStep: GoalStoreResetStep
}

export interface GoalVerificationRunRecord {
  runId: string
  goalId: string
  requestId: string
  criterion: GoalProofCriterion
  evaluatedVerdict?: { decision: 'approved' | 'rejected'; reason: string } | null
  reviewKind: GoalVerificationReviewKind
  authorityActor: string
  startedAt: number
  status: GoalVerificationRunStatus
  elapsedSeconds?: number
  evaluatorRuntime?: string
  detail?: string
  tools?: VerificationToolObservation[]
}

export interface DashboardGoalVerificationRunsResponse {
  runs: GoalVerificationRunRecord[]
  skippedScans: GoalVerificationScanSkippedRecord[]
  count: number
  generatedAt: string
}

type RelayGoalVerificationRow =
  DashboardGoalVerificationRunsQuery$data['goalVerificationRuns']['rows'][number]
type RelayReviewRun = Extract<RelayGoalVerificationRow, { readonly __typename: 'GoalVerificationReviewRun' }>
type RelayScanSkipped = Extract<RelayGoalVerificationRow, { readonly __typename: 'GoalVerificationScanSkipped' }>

function protocolError(message: string): never {
  throw new RelayTransportError({
    kind: 'decode',
    status: 200,
    code: 'invalid_goal_verification_runs',
    message: `Invalid Goal verification runs response: ${message}`,
    retryable: false,
  })
}

function nonEmptyString(value: unknown, context: string): string {
  if (typeof value !== 'string' || value.trim().length === 0) {
    protocolError(`${context} must be a non-empty string`)
  }
  return value
}

function serverNonBlank(value: unknown, context: string): string {
  if (typeof value !== 'string' || isServerBlank(value)) {
    protocolError(`${context} must be a non-blank string`)
  }
  return value
}

function goalIdString(value: unknown, context: string): string {
  const id = nonblankGoalId(value)
  if (id === undefined) protocolError(`${context} must be a non-empty Goal ID`)
  return id
}

function finiteNonNegative(value: unknown, context: string): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    protocolError(`${context} must be a finite non-negative number`)
  }
  return value
}

function mapUnavailableReason(
  raw: RelayScanSkipped['unavailable']['reason'],
  context: string,
): GoalStoreUnavailableReason {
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
      protocolError(`${context}.reason has unknown value ${JSON.stringify(raw)}`)
  }
}

function mapMirrorStatus(
  raw: RelayScanSkipped['unavailable']['mirror']['status'],
  context: string,
): GoalStoreMirrorStatus {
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
      protocolError(`${context}.mirror.status has unknown value ${JSON.stringify(raw)}`)
  }
}

function mapResetStep(
  raw: RelayScanSkipped['unavailable']['resetStep'],
  context: string,
): GoalStoreResetStep {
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
      protocolError(`${context}.resetStep has unknown value ${JSON.stringify(raw)}`)
  }
}

function mapMeasure(raw: RelayReviewRun['criterion']['measure'], context: string): GoalMeasure {
  switch (raw.__typename) {
    case 'GoalCountMeasure':
      if (!Number.isSafeInteger(raw.total)) {
        protocolError(`${context}.total must be a safe integer`)
      }
      return { kind: 'count', noun: serverNonBlank(raw.noun, `${context}.noun`), total: raw.total }
    case 'GoalQuantityMeasure': {
      let direction: 'at_least' | 'at_most'
      switch (raw.direction) {
        case 'AT_LEAST':
          direction = 'at_least'
          break
        case 'AT_MOST':
          direction = 'at_most'
          break
        default:
          protocolError(`${context}.direction has unknown value ${JSON.stringify(raw.direction)}`)
      }
      if (typeof raw.target !== 'number' || !Number.isFinite(raw.target)) {
        protocolError(`${context}.target must be a finite number`)
      }
      return {
        kind: 'quantity',
        unit: serverNonBlank(raw.unit, `${context}.unit`),
        direction,
        target: raw.target,
      }
    }
    case 'GoalDoneWhenMeasure':
      return { kind: 'done_when', condition: serverNonBlank(raw.condition, `${context}.condition`) }
    default:
      protocolError(`${context} has unknown typename ${JSON.stringify(raw.__typename)}`)
  }
}

function mapCriterion(raw: RelayReviewRun['criterion'], context: string): GoalProofCriterion {
  if (typeof raw.title !== 'string') {
    protocolError(`${context}.title must be a string`)
  }
  return {
    revision: serverNonBlank(raw.revision, `${context}.revision`),
    title: raw.title,
    measure: mapMeasure(raw.measure, `${context}.measure`),
    procedure: serverNonBlank(raw.procedure, `${context}.procedure`),
  }
}

function mapReviewKind(
  raw: RelayReviewRun['reviewKind'],
  context: string,
): GoalVerificationReviewKind {
  switch (raw) {
    case 'PROOF':
      return 'proof'
    default:
      protocolError(`${context}.reviewKind has unknown value ${JSON.stringify(raw)}`)
  }
}

function mapScanSkipped(raw: RelayScanSkipped, context: string): GoalVerificationScanSkippedRecord {
  const unavailable = raw.unavailable
  const reason = mapUnavailableReason(unavailable.reason, `${context}.unavailable`)
  const field = unavailable.field ?? null
  if (field !== null && typeof field !== 'string') {
    protocolError(`${context}.unavailable.field must be a string or null`)
  }
  if (reason === 'schema_rejected' && field === null) {
    protocolError(`${context}.schema_rejected requires a field`)
  }
  if (reason !== 'schema_rejected' && field !== null) {
    protocolError(`${context}.${reason} carries a field`)
  }
  const mirrorStatus = mapMirrorStatus(unavailable.mirror.status, `${context}.unavailable`)
  const goalCount = unavailable.mirror.goalCount ?? null
  if (mirrorStatus === 'mirror_decodes') {
    if (typeof goalCount !== 'number' || !Number.isSafeInteger(goalCount) || goalCount < 0) {
      protocolError(`${context}.unavailable.mirror.goalCount must be a non-negative integer`)
    }
  } else if (goalCount !== null) {
    protocolError(`${context}.${mirrorStatus} carries a goalCount`)
  }
  const resetStep = mapResetStep(unavailable.resetStep, `${context}.unavailable`)
  return {
    runId: nonEmptyString(raw.runId, `${context}.runId`),
    startedAt: finiteNonNegative(raw.startedAt, `${context}.startedAt`),
    reason,
    field,
    file: nonEmptyString(unavailable.file, `${context}.unavailable.file`),
    mirror: { status: mirrorStatus, goalCount },
    resetStep,
  }
}

function mapReviewRun(raw: RelayReviewRun, context: string): GoalVerificationRunRecord {
  const base = {
    runId: nonEmptyString(raw.runId, `${context}.runId`),
    goalId: goalIdString(raw.goalId, `${context}.goalId`),
    requestId: nonEmptyString(raw.requestId, `${context}.requestId`),
    criterion: mapCriterion(raw.criterion, `${context}.criterion`),
    reviewKind: mapReviewKind(raw.reviewKind, context),
    authorityActor: nonEmptyString(raw.authorityActor, `${context}.authorityActor`),
    startedAt: finiteNonNegative(raw.startedAt, `${context}.startedAt`),
  }
  const state = raw.state
  switch (state.__typename) {
    case 'GoalVerificationRunRunning':
      return {
        ...base,
        status: 'running',
        evaluatedVerdict: undefined,
        elapsedSeconds: undefined,
        evaluatorRuntime: undefined,
        detail: undefined,
        tools: undefined,
      }
    case 'GoalVerificationRunCompleted': {
      const elapsedSeconds = finiteNonNegative(state.elapsedSeconds, `${context}.state.elapsedSeconds`)
      const evaluatorRuntime =
        state.evaluatorRuntime == null
          ? undefined
          : nonEmptyString(state.evaluatorRuntime, `${context}.state.evaluatorRuntime`)
      const tools = state.tools.map((tool, toolIndex) =>
        mapRelayVerificationToolObservation(tool, `${context}.state.tools[${toolIndex}]`),
      )
      let evaluatedVerdict: { decision: 'approved' | 'rejected'; reason: string } | null = null
      if (state.evaluatedVerdict != null) {
        let decision: 'approved' | 'rejected'
        switch (state.evaluatedVerdict.decision) {
          case 'APPROVED':
            decision = 'approved'
            break
          case 'REJECTED':
            decision = 'rejected'
            break
          default:
            protocolError(
              `${context}.state.evaluatedVerdict.decision has unknown value ${JSON.stringify(state.evaluatedVerdict.decision)}`,
            )
        }
        evaluatedVerdict = {
          decision,
          reason: nonEmptyString(
            state.evaluatedVerdict.reason,
            `${context}.state.evaluatedVerdict.reason`,
          ),
        }
      }
      const outcome = state.outcome
      switch (outcome.__typename) {
        case 'GoalVerificationOutcomeReviewed':
          if (evaluatedVerdict === null) {
            protocolError(`${context} requires an evaluated verdict`)
          }
          return {
            ...base,
            status: 'reviewed',
            evaluatedVerdict,
            elapsedSeconds,
            evaluatorRuntime,
            detail: undefined,
            tools,
          }
        case 'GoalVerificationOutcomeCommitted':
          if (evaluatedVerdict === null) {
            protocolError(`${context} requires an evaluated verdict`)
          }
          return {
            ...base,
            status: 'committed',
            evaluatedVerdict,
            elapsedSeconds,
            evaluatorRuntime,
            detail: undefined,
            tools,
          }
        case 'GoalVerificationOutcomeDeferred':
          return {
            ...base,
            status: 'deferred',
            evaluatedVerdict,
            elapsedSeconds,
            evaluatorRuntime,
            detail: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            tools,
          }
        case 'GoalVerificationOutcomeRaised':
          return {
            ...base,
            status: 'raised',
            evaluatedVerdict,
            elapsedSeconds,
            evaluatorRuntime,
            detail: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            tools,
          }
        case 'GoalVerificationOutcomeSuperseded':
          return {
            ...base,
            status: 'superseded',
            evaluatedVerdict,
            elapsedSeconds,
            evaluatorRuntime,
            detail: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            tools,
          }
        case 'GoalVerificationOutcomeReviewCancelled':
          return {
            ...base,
            status: 'review_cancelled',
            evaluatedVerdict,
            elapsedSeconds,
            evaluatorRuntime,
            detail: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            tools,
          }
        default:
          protocolError(`${context}.state.outcome has unknown typename ${JSON.stringify(outcome.__typename)}`)
      }
    }
    default:
      protocolError(`${context}.state has unknown typename ${JSON.stringify(state.__typename)}`)
  }
}

export function mapRelayGoalVerificationRunsResponse(
  data: DashboardGoalVerificationRunsQuery$data,
): DashboardGoalVerificationRunsResponse {
  const snapshot = data.goalVerificationRuns
  const runs: GoalVerificationRunRecord[] = []
  const skippedScans: GoalVerificationScanSkippedRecord[] = []
  snapshot.rows.forEach((row, index) => {
    const context = `rows[${index}]`
    switch (row.__typename) {
      case 'GoalVerificationReviewRun':
        runs.push(mapReviewRun(row, context))
        break
      case 'GoalVerificationScanSkipped':
        skippedScans.push(mapScanSkipped(row, context))
        break
      default:
        protocolError(`${context} has unknown typename ${JSON.stringify(row.__typename)}`)
    }
  })
  return {
    runs,
    skippedScans,
    count: runs.length + skippedScans.length,
    generatedAt: nonEmptyString(snapshot.generatedAt, 'goalVerificationRuns.generatedAt'),
  }
}

export async function fetchGoalVerificationRuns(
  opts?: AbortableRequestOptions,
): Promise<DashboardGoalVerificationRunsResponse> {
  const res = await fetchRelayQuery<DashboardGoalVerificationRunsQuery>(
    dashboardGoalVerificationRunsQuery,
    {},
    opts?.signal ? { signal: opts.signal } : {},
  )
  if (!res.ok) {
    throw new RelayTransportError(res.error)
  }
  return mapRelayGoalVerificationRunsResponse(res.value)
}
