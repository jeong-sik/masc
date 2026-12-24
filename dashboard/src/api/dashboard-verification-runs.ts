// MASC Dashboard — completion-authority review registry Relay fetcher + mapper.
//
// Backend: lib/verification_run_registry.ml -> lib/graphql_verification_runs.ml (Query.verificationRuns)
//
// Distinct from the verification *requests* surface: a request is what a Keeper
// submitted, a run is what the completion authority did with it. Only the
// registry shows a review that produced no verdict at all.

import { graphql } from 'relay-runtime'
import { fetchRelayQuery, RelayTransportError } from '../core/relay-environment'
import type { AbortableRequestOptions } from './core'
import type {
  DashboardVerificationRunsQuery,
  DashboardVerificationRunsQuery$data,
} from '../__generated__/DashboardVerificationRunsQuery.graphql'

const dashboardVerificationRunsQuery = graphql`
  query DashboardVerificationRunsQuery {
    verificationRuns {
      __typename
      ... on VerificationRunsSnapshot {
      generatedAt
      runs {
        verificationId
        taskId
        producer
        authorityKind
        authorityActor
        startedAt
        state {
          __typename
          ... on VerificationRunRunning {
            running
          }
          ... on VerificationRunCompleted {
            evaluatorRuntime
            elapsedSeconds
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
              ... on VerificationOutcomeApproved {
                reason
              }
              ... on VerificationOutcomeRejected {
                reason
              }
              ... on VerificationOutcomeInfrastructureUnavailable {
                stage
                detail
              }
              ... on VerificationOutcomeNotReviewed {
                gate
                detail
              }
              ... on VerificationOutcomeCommitFailed {
                detail
              }
              ... on VerificationOutcomeExecutionPending {
                detail
              }
              ... on VerificationOutcomeExecutionRepairRequired {
                detail
              }
              ... on VerificationOutcomeRaised {
                detail
              }
              ... on VerificationOutcomeReviewCancelled {
                detail
              }
              ... on VerificationOutcomeSuperseded {
                authority
              }
            }
          }
        }
      }
      }
      ... on VerificationRunsUnavailable {
        detail
      }
    }
  }
`

/** How a completion-authority review ended, mirroring the closed backend
    Verification_run_registry.status_label vocabulary. */
export type VerificationRunStatusLabel =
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

export type VerificationToolDisposition = 'completed' | 'deferred' | 'failed'

export interface VerificationToolObservation {
  toolName: string
  input: unknown
  disposition: VerificationToolDisposition
  outputExcerpt: string
  outputTruncated: boolean
  durationMs: number
  finishedAt: number
}

/** One tracked review from the registry.

    `cause` is the operator-readable reason the outcome happened, flattened from
    the backend's per-outcome field (`reason` on an approval or a rejection,
    `detail` on the failure or cancellation shapes, `authority` on a
    superseded review). Absent on `running`.
    An approval whose reviewer stated nothing carries an empty string. */
export interface VerificationRunRecord {
  verificationId: string
  taskId: string
  producer: string
  authorityKind: 'SYSTEM_LLM_AGENT' | 'HUMAN_OPERATOR'
  authorityActor: string
  startedAt: number // unix seconds
  status: VerificationRunStatusLabel
  elapsedSeconds?: number
  evaluatorRuntime?: string
  cause?: string
  /** Which gate declined to produce a verdict; `not_reviewed` rows only. */
  gate?: 'STRUCTURED_TOOL' | 'INVALID_VERDICT' | 'EVALUATOR_UNAVAILABLE'
  /** Which pre-review boundary was unavailable. */
  infrastructureStage?: 'review_preparation' | 'lookup_surface'
  tools?: VerificationToolObservation[]
}

export interface DashboardVerificationRunsResponse {
  runs: VerificationRunRecord[]
  count: number
  generatedAt: string
}

export interface RelayVerificationToolObservationShape {
  readonly toolName: string
  readonly inputJson: string
  readonly disposition: 'COMPLETED' | 'DEFERRED' | 'FAILED' | '%future added value'
  readonly outputExcerpt: string
  readonly outputTruncated: boolean
  readonly durationMs: number
  readonly finishedAt: number
}

function protocolError(message: string): never {
  throw new RelayTransportError({
    kind: 'decode',
    status: 200,
    code: 'invalid_verification_runs',
    message: `Invalid verification runs response: ${message}`,
    retryable: false,
  })
}

function nonEmptyString(value: unknown, context: string): string {
  if (typeof value !== 'string' || value.trim().length === 0) {
    protocolError(`${context} must be a non-empty string`)
  }
  return value
}

function authorityKindOf(value: unknown, context: string): VerificationRunRecord['authorityKind'] {
  const kind = nonEmptyString(value, context)
  if (kind === 'SYSTEM_LLM_AGENT' || kind === 'HUMAN_OPERATOR') return kind
  return protocolError(`${context} must be SYSTEM_LLM_AGENT or HUMAN_OPERATOR`)
}

function gateOf(value: unknown, context: string): NonNullable<VerificationRunRecord['gate']> {
  const gate = nonEmptyString(value, context)
  if (gate === 'STRUCTURED_TOOL' || gate === 'INVALID_VERDICT' || gate === 'EVALUATOR_UNAVAILABLE') {
    return gate
  }
  return protocolError(`${context} must be a known gate`)
}

function stringValue(value: unknown, context: string): string {
  if (typeof value !== 'string') {
    protocolError(`${context} must be a string`)
  }
  return value
}

function finiteNonNegative(value: unknown, context: string): number {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0) {
    protocolError(`${context} must be a finite non-negative number`)
  }
  return value
}

function mapToolDisposition(
  raw: RelayVerificationToolObservationShape['disposition'],
  context: string,
): VerificationToolDisposition {
  switch (raw) {
    case 'COMPLETED':
      return 'completed'
    case 'DEFERRED':
      return 'deferred'
    case 'FAILED':
      return 'failed'
    default:
      protocolError(`${context}.disposition has unknown value ${JSON.stringify(raw)}`)
  }
}

function mapInfrastructureStage(
  raw: 'REVIEW_PREPARATION' | 'LOOKUP_SURFACE' | '%future added value',
  context: string,
): 'review_preparation' | 'lookup_surface' {
  switch (raw) {
    case 'REVIEW_PREPARATION':
      return 'review_preparation'
    case 'LOOKUP_SURFACE':
      return 'lookup_surface'
    default:
      protocolError(`${context}.stage has unknown value ${JSON.stringify(raw)}`)
  }
}

export function mapRelayVerificationToolObservation(
  raw: RelayVerificationToolObservationShape,
  context: string,
): VerificationToolObservation {
  if (typeof raw.inputJson !== 'string') {
    protocolError(`${context}.inputJson must be a string`)
  }
  let input: unknown
  try {
    input = JSON.parse(raw.inputJson)
  } catch {
    protocolError(`${context}.inputJson is not valid JSON`)
  }
  if (typeof raw.outputTruncated !== 'boolean') {
    protocolError(`${context}.outputTruncated must be a boolean`)
  }
  return {
    toolName: nonEmptyString(raw.toolName, `${context}.toolName`),
    input,
    disposition: mapToolDisposition(raw.disposition, context),
    outputExcerpt: stringValue(raw.outputExcerpt, `${context}.outputExcerpt`),
    outputTruncated: raw.outputTruncated,
    durationMs: finiteNonNegative(raw.durationMs, `${context}.durationMs`),
    finishedAt: finiteNonNegative(raw.finishedAt, `${context}.finishedAt`),
  }
}

type RelayVerificationRun = Extract<
  DashboardVerificationRunsQuery$data['verificationRuns'],
  { readonly __typename: 'VerificationRunsSnapshot' }
>['runs'][number]

function mapRun(raw: RelayVerificationRun, index: number): VerificationRunRecord {
  const context = `runs[${index}]`
  const base = {
    verificationId: nonEmptyString(raw.verificationId, `${context}.verificationId`),
    taskId: nonEmptyString(raw.taskId, `${context}.taskId`),
    producer: nonEmptyString(raw.producer, `${context}.producer`),
    authorityKind: authorityKindOf(raw.authorityKind, `${context}.authorityKind`),
    authorityActor: nonEmptyString(raw.authorityActor, `${context}.authorityActor`),
    startedAt: finiteNonNegative(raw.startedAt, `${context}.startedAt`),
  }
  const state = raw.state
  switch (state.__typename) {
    case 'VerificationRunRunning':
      return {
        ...base,
        status: 'running',
        elapsedSeconds: undefined,
        evaluatorRuntime: undefined,
        cause: undefined,
        gate: undefined,
        infrastructureStage: undefined,
        tools: undefined,
      }
    case 'VerificationRunCompleted': {
      const elapsedSeconds = finiteNonNegative(state.elapsedSeconds, `${context}.state.elapsedSeconds`)
      const evaluatorRuntime =
        state.evaluatorRuntime == null
          ? undefined
          : nonEmptyString(state.evaluatorRuntime, `${context}.state.evaluatorRuntime`)
      const tools = state.tools.map((tool, toolIndex) =>
        mapRelayVerificationToolObservation(tool, `${context}.state.tools[${toolIndex}]`),
      )
      const outcome = state.outcome
      switch (outcome.__typename) {
        case 'VerificationOutcomeApproved':
          return {
            ...base,
            status: 'approved',
            elapsedSeconds,
            evaluatorRuntime,
            cause: stringValue(outcome.reason, `${context}.state.outcome.reason`),
            gate: undefined,
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeRejected':
          return {
            ...base,
            status: 'rejected',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.reason, `${context}.state.outcome.reason`),
            gate: undefined,
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeInfrastructureUnavailable':
          return {
            ...base,
            status: 'infrastructure_unavailable',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            gate: undefined,
            infrastructureStage: mapInfrastructureStage(outcome.stage, `${context}.state.outcome`),
            tools,
          }
        case 'VerificationOutcomeNotReviewed':
          return {
            ...base,
            status: 'not_reviewed',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            gate: gateOf(outcome.gate, `${context}.state.outcome.gate`),
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeCommitFailed':
          return {
            ...base,
            status: 'commit_failed',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            gate: undefined,
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeExecutionPending':
          return {
            ...base,
            status: 'execution_pending',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            gate: undefined,
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeExecutionRepairRequired':
          return {
            ...base,
            status: 'execution_repair_required',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            gate: undefined,
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeRaised':
          return {
            ...base,
            status: 'raised',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            gate: undefined,
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeReviewCancelled':
          return {
            ...base,
            status: 'review_cancelled',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.detail, `${context}.state.outcome.detail`),
            gate: undefined,
            infrastructureStage: undefined,
            tools,
          }
        case 'VerificationOutcomeSuperseded':
          return {
            ...base,
            status: 'superseded_by',
            elapsedSeconds,
            evaluatorRuntime,
            cause: nonEmptyString(outcome.authority, `${context}.state.outcome.authority`),
            gate: undefined,
            infrastructureStage: undefined,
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

export function mapRelayVerificationRunsResponse(
  data: DashboardVerificationRunsQuery$data,
): DashboardVerificationRunsResponse {
  const snapshot = data.verificationRuns
  if (snapshot.__typename === 'VerificationRunsUnavailable') {
    protocolError(`verificationRuns unavailable: ${snapshot.detail}`)
  }
  if (snapshot.__typename !== 'VerificationRunsSnapshot') {
    protocolError(`verificationRuns has unknown typename ${JSON.stringify(snapshot.__typename)}`)
  }
  const runs = snapshot.runs.map(mapRun)
  return {
    runs,
    count: runs.length,
    generatedAt: nonEmptyString(snapshot.generatedAt, 'verificationRuns.generatedAt'),
  }
}

export async function fetchVerificationRuns(
  opts?: AbortableRequestOptions,
): Promise<DashboardVerificationRunsResponse> {
  const res = await fetchRelayQuery<DashboardVerificationRunsQuery>(
    dashboardVerificationRunsQuery,
    {},
    opts?.signal ? { signal: opts.signal } : {},
  )
  if (!res.ok) {
    throw new RelayTransportError(res.error)
  }
  return mapRelayVerificationRunsResponse(res.value)
}
