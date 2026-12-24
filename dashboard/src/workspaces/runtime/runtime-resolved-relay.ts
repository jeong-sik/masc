import { graphql, readInlineData } from 'relay-runtime'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type { RuntimeProviderAdmission } from '../../api/schemas/runtime-resolved'
import type {
  ExactSlotKind,
  RuntimeAssignment,
  RuntimeAttemptFailure,
  RuntimeCredentialState,
  RuntimeExactLanes,
  RuntimeFailedAttempt,
  RuntimeLaneOrder,
  RuntimeQuotaRest,
  RuntimeResolution,
  RuntimeResolvedPayload,
  RuntimeReviewModelStatus,
  RuntimeStanding,
} from './types'
import type {
  RuntimeResolvedQuery,
  RuntimeResolvedQuery$data,
} from '../../__generated__/RuntimeResolvedQuery.graphql'
import type {
  RuntimeResolvedRuntime_runtime$data,
  RuntimeResolvedRuntime_runtime$key,
} from '../../__generated__/RuntimeResolvedRuntime_runtime.graphql'

const runtimeResolvedRuntimeFragment = graphql`
  fragment RuntimeResolvedRuntime_runtime on RuntimeResolvedRuntime @inline {
    runtimeId
    provider
    providerId
    model
    modelTableId
    bindingTableKey
    declaredReasoningEffort
    exactSlotKind
    exactBodyDeadlineMissing
    effectiveMaxContext
    maxContextSource
    maxOutputTokens
    isLocal
    isDefault
    credentialState
    credentialReady
    reviewModel {
      modelIdentity
      displayLabel
      effectiveEffort
      isAntigravity
      status
    }
    supportsImageInput
    supportsImageOutput
    lastAnsweredAt
    quotaRest {
      cause
      resetStated
      until
    }
    failedAttempt {
      notedAt
      failure
      recordedBy
    }
    standing {
      state
      cause
      until {
        at
        by
      }
    }
    accountFactNotedAt
    admission {
      scope
      declaredMax
      enforcedForRuntime
      slots {
        maxSlots
        active
        available
        queueLength
      }
    }
  }
`

const runtimeResolvedQuery = graphql`
  query RuntimeResolvedQuery {
    runtimeResolved {
      generatedAt
      configPath
      defaultRoute
      spareLane
      defaultRuntime {
        ...RuntimeResolvedRuntime_runtime
      }
      runtimes {
        ...RuntimeResolvedRuntime_runtime
      }
      lanes {
        laneId
        declared
        runtimeIds
        order
      }
      exactLanes {
        __typename
        ... on RuntimeExactLanesRead {
          lanes {
            laneId
            runtimeIds
          }
        }
        ... on RuntimeExactLanesUnavailable {
          reason
        }
      }
      assignments {
        keeper
        assignmentSource
        resolved {
          __typename
          ... on RuntimeAssignmentLane {
            laneId
          }
          ... on RuntimeAssignmentMissing {
            missing
          }
          ... on RuntimeAssignmentUnavailable {
            runtimeId
            message
            providerId
            providerLabel
            modelId
          }
        }
      }
      media {
        visionReader
        imageGenerator
      }
      reviewModelCatalog {
        families {
          modelIdentity
          variantModelIds
        }
        unspecifiedModels
      }
    }
  }
`

export type RelayRuntimeResolvedRuntime = Omit<RuntimeResolvedRuntime_runtime$data, ' $fragmentType'>

const MAX_CONTEXT_SOURCES = new Set<RuntimeResolution['max_context_source']>([
  'override',
  'capability',
  'override_clamped_by_capability',
  'provider_override',
  'binding_override',
  'provider_override_clamped_by_capability',
  'binding_override_clamped_by_capability',
])

function decodeError(message: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'invalid_runtime_resolved',
    message,
    retryable: false,
  }
}

function requireFiniteNumber(val: unknown, label: string): number {
  if (typeof val !== 'number' || !Number.isFinite(val)) {
    throw new Error(`Query.runtimeResolved: ${label} must be a finite number`)
  }
  return val
}

function requireNonNegativeInt(val: unknown, label: string): number {
  if (typeof val !== 'number' || !Number.isInteger(val) || val < 0) {
    throw new Error(`Query.runtimeResolved: ${label} must be a non-negative integer`)
  }
  return val
}

function mapMaxContextSource(raw: string): RuntimeResolution['max_context_source'] {
  if (MAX_CONTEXT_SOURCES.has(raw as RuntimeResolution['max_context_source'])) {
    return raw as RuntimeResolution['max_context_source']
  }
  throw new Error(`Query.runtimeResolved: unknown maxContextSource: ${raw}`)
}

function mapCredentialState(
  state: RuntimeResolvedRuntime_runtime$data['credentialState'],
): RuntimeCredentialState {
  switch (state) {
    case 'CONFIGURED':
      return 'configured'
    case 'NOT_REQUIRED':
      return 'not_required'
    case 'CLIENT_MANAGED':
      return 'client_managed'
    case 'PERSON_SCOPED':
      return 'person_scoped'
    case 'MISSING':
      return 'missing'
    case 'UNCONFIGURED':
      return 'unconfigured'
    default: {
      const _: '%future added value' = state
      throw new Error(`Query.runtimeResolved: unknown RuntimeCredentialState: ${String(_)}`)
    }
  }
}

function mapQuotaRest(
  raw: RuntimeResolvedRuntime_runtime$data['quotaRest'],
): RuntimeQuotaRest | null {
  if (!raw) return null
  let cause: RuntimeQuotaRest['cause']
  switch (raw.cause) {
    case 'PAYMENT_REFUSED':
      cause = 'payment_refused'
      break
    case 'PROVIDER_QUOTA_REFUSED':
      cause = 'provider_quota_refused'
      break
    case 'USAGE_READ':
      cause = 'usage_read'
      break
    default: {
      const _: '%future added value' = raw.cause
      throw new Error(`Query.runtimeResolved: unknown RuntimeQuotaRestCause: ${String(_)}`)
    }
  }
  return {
    cause,
    reset_stated: raw.resetStated,
    until: requireFiniteNumber(raw.until, 'quotaRest.until'),
  }
}

function mapAttemptFailure(
  failure: NonNullable<RuntimeResolvedRuntime_runtime$data['failedAttempt']>['failure'],
): RuntimeAttemptFailure {
  switch (failure) {
    case 'SERVER_ERROR':
      return 'server_error'
    case 'PROVIDER_CAPACITY':
      return 'provider_capacity'
    case 'NETWORK_TRANSIENT':
      return 'network_transient'
    case 'PROVIDER_TIMEOUT':
      return 'provider_timeout'
    default: {
      const _: '%future added value' = failure
      throw new Error(`Query.runtimeResolved: unknown RuntimeAttemptFailure: ${String(_)}`)
    }
  }
}

function mapFailedAttempt(
  raw: RuntimeResolvedRuntime_runtime$data['failedAttempt'],
): RuntimeFailedAttempt | null {
  if (!raw) return null
  return {
    noted_at: requireFiniteNumber(raw.notedAt, 'failedAttempt.notedAt'),
    failure: mapAttemptFailure(raw.failure),
    recorded_by: raw.recordedBy,
  }
}

function mapStandingState(
  state: RelayRuntimeResolvedRuntime['standing']['state'],
): RuntimeStanding['state'] {
  switch (state) {
    case 'BLOCKED_ACCOUNT':
      return 'blocked_account'
    case 'DEFERRED':
      return 'deferred'
    case 'BLOCKED':
      return 'blocked'
    case 'VERIFIED':
      return 'verified'
    case 'UNVERIFIED':
      return 'unverified'
    default: {
      const _: '%future added value' = state
      throw new Error(`Query.runtimeResolved: unknown RuntimeStandingState: ${String(_)}`)
    }
  }
}

function mapStandingCause(
  cause: RelayRuntimeResolvedRuntime['standing']['cause'],
): RuntimeStanding['cause'] {
  if (cause === null || cause === undefined) return null
  switch (cause) {
    case 'RATE':
      return 'rate'
    case 'WINDOW':
      return 'window'
    case 'PAYMENT':
      return 'payment'
    case 'CREDENTIAL':
      return 'credential'
    case 'PROVIDER':
      return 'provider'
    case 'CONNECTION':
      return 'connection'
    case 'REQUEST':
      return 'request'
    case 'KEY_MISSING':
      return 'key_missing'
    case 'PROGRAM_MISSING':
      return 'program_missing'
    default: {
      const _: '%future added value' = cause
      throw new Error(`Query.runtimeResolved: unknown RuntimeStandingCause: ${String(_)}`)
    }
  }
}

function mapStandingUntilBy(
  by: NonNullable<RelayRuntimeResolvedRuntime['standing']['until']>['by'],
): NonNullable<RuntimeStanding['until_by']> {
  switch (by) {
    case 'PROVIDER':
      return 'provider'
    case 'MASC':
      return 'masc'
    default: {
      const _: '%future added value' = by
      throw new Error(`Query.runtimeResolved: unknown RuntimeStandingUntilBy: ${String(_)}`)
    }
  }
}

function mapStanding(
  raw: RuntimeResolvedRuntime_runtime$data['standing'],
): RuntimeStanding {
  return {
    state: mapStandingState(raw.state),
    cause: mapStandingCause(raw.cause),
    until: raw.until ? requireFiniteNumber(raw.until.at, 'standing.until.at') : null,
    until_by: raw.until ? mapStandingUntilBy(raw.until.by) : null,
  }
}

function mapAdmission(
  raw: NonNullable<RuntimeResolvedRuntime_runtime$data['admission']>,
): RuntimeProviderAdmission['admission'] {
  let scope: RuntimeProviderAdmission['admission']['scope']
  switch (raw.scope) {
    case 'ENDPOINT_CREDENTIAL':
      scope = 'process_endpoint_credential'
      break
    case 'ADMISSION_ACCOUNT':
      scope = 'process_admission_account'
      break
    default: {
      const _: '%future added value' = raw.scope
      throw new Error(`Query.runtimeResolved: unknown RuntimeAdmissionScope: ${String(_)}`)
    }
  }
  const declared_max =
    raw.declaredMax === null || raw.declaredMax === undefined
      ? null
      : requireNonNegativeInt(raw.declaredMax, 'admission.declaredMax')
  const snapshot = raw.slots
    ? {
        max_slots: requireNonNegativeInt(raw.slots.maxSlots, 'admission.slots.maxSlots'),
        active: requireNonNegativeInt(raw.slots.active, 'admission.slots.active'),
        available: requireNonNegativeInt(raw.slots.available, 'admission.slots.available'),
        queue_length: requireNonNegativeInt(raw.slots.queueLength, 'admission.slots.queueLength'),
      }
    : null
  return {
    scope,
    declared_max,
    enforced_for_runtime: raw.enforcedForRuntime,
    snapshot,
  }
}

function mapExactSlotKind(kind: RelayRuntimeResolvedRuntime['exactSlotKind']): ExactSlotKind {
  switch (kind) {
    case 'HTTP':
      return 'http'
    case 'CLI':
      return 'cli'
    default: {
      const _: '%future added value' = kind
      throw new Error(`Query.runtimeResolved: unknown ExactSlotKind: ${String(_)}`)
    }
  }
}

function mapReviewModelStatus(
  status: RelayRuntimeResolvedRuntime['reviewModel']['status'],
): RuntimeReviewModelStatus {
  switch (status) {
    case 'ELIGIBLE':
      return 'eligible'
    case 'MODEL_UNSPECIFIED':
      return 'model_unspecified'
    case 'MODEL_UNSUPPORTED':
      return 'model_unsupported'
    case 'EFFORT_INVALID':
      return 'effort_invalid'
    default: {
      const _: '%future added value' = status
      throw new Error(`Query.runtimeResolved: unknown RuntimeReviewModelStatus: ${String(_)}`)
    }
  }
}

function mapRuntimeResolution(
  raw: RelayRuntimeResolvedRuntime,
): {
  readonly runtime: RuntimeResolution
  readonly providerAdmission: RuntimeProviderAdmission | null
} {
  const admission = raw.admission ? mapAdmission(raw.admission) : null
  const runtime: RuntimeResolution = {
    id: raw.runtimeId,
    provider: raw.provider,
    provider_id: raw.providerId,
    model: raw.model,
    model_table_id: raw.modelTableId,
    binding_table_key: raw.bindingTableKey,
    declared_reasoning_effort: raw.declaredReasoningEffort,
    exact_body_deadline_missing: raw.exactBodyDeadlineMissing,
    effective_max_context: requireFiniteNumber(raw.effectiveMaxContext, 'effectiveMaxContext'),
    max_context_source: mapMaxContextSource(raw.maxContextSource),
    api_max_concurrent: admission ? admission.declared_max : null,
    max_output_tokens:
      raw.maxOutputTokens === null || raw.maxOutputTokens === undefined
        ? null
        : requireFiniteNumber(raw.maxOutputTokens, 'maxOutputTokens'),
    is_local: raw.isLocal,
    is_default: raw.isDefault,
    credential_state: mapCredentialState(raw.credentialState),
    credential_ready: raw.credentialReady,
    review_model: {
      model_identity: raw.reviewModel.modelIdentity,
      display_label: raw.reviewModel.displayLabel,
      effective_effort: raw.reviewModel.effectiveEffort ?? null,
      is_antigravity: raw.reviewModel.isAntigravity,
      status: mapReviewModelStatus(raw.reviewModel.status),
    },
    quota_rest: mapQuotaRest(raw.quotaRest),
    capabilities: {
      supports_image_input: raw.supportsImageInput,
      supports_image_output: raw.supportsImageOutput,
      vision_input: raw.supportsImageInput,
      image_output: raw.supportsImageOutput,
    },
    supports_image_input: raw.supportsImageInput,
    supports_image_output: raw.supportsImageOutput,
    vision_input: raw.supportsImageInput,
    image_output: raw.supportsImageOutput,
    failed_attempt: mapFailedAttempt(raw.failedAttempt),
    standing: mapStanding(raw.standing),
    account_fact_noted_at:
      raw.accountFactNotedAt === null || raw.accountFactNotedAt === undefined
        ? null
        : requireFiniteNumber(raw.accountFactNotedAt, 'accountFactNotedAt'),
    exact_slot_kind: mapExactSlotKind(raw.exactSlotKind),
    last_success:
      raw.lastAnsweredAt === null || raw.lastAnsweredAt === undefined
        ? null
        : {
            started_at: null,
            at: requireFiniteNumber(raw.lastAnsweredAt, 'lastAnsweredAt'),
          },
  }
  return {
    runtime,
    providerAdmission: admission ? { runtime_id: raw.runtimeId, admission } : null,
  }
}

function mapExactLanes(
  raw: RuntimeResolvedQuery$data['runtimeResolved']['exactLanes'],
): RuntimeExactLanes {
  switch (raw.__typename) {
    case 'RuntimeExactLanesRead':
      return {
        state: 'read',
        lanes: raw.lanes.map((lane) => ({
          id: lane.laneId,
          runtime_ids: [...lane.runtimeIds],
        })),
      }
    case 'RuntimeExactLanesUnavailable':
      return {
        state: 'unavailable',
        reason: raw.reason,
      }
    default: {
      const _: '%other' = raw.__typename
      throw new Error(`Query.runtimeResolved: unknown RuntimeExactLanesResult: ${String(_)}`)
    }
  }
}

function laneOrderOf(
  order: RuntimeResolvedQuery$data['runtimeResolved']['lanes'][number]['order'],
): RuntimeLaneOrder {
  switch (order) {
    case 'FIXED':
      return 'fixed'
    case 'SPREAD_BY_KEEPER':
      return 'spread_by_keeper'
    default: {
      const _: '%future added value' = order
      throw new Error(`Query.runtimeResolved: unknown RuntimeLaneOrder: ${String(_)}`)
    }
  }
}

function mapAssignment(
  raw: RuntimeResolvedQuery$data['runtimeResolved']['assignments'][number],
): RuntimeAssignment {
  let assignment_source: RuntimeAssignment['assignment_source']
  switch (raw.assignmentSource) {
    case 'EXPLICIT':
      assignment_source = 'explicit'
      break
    case 'DEFAULT':
      assignment_source = 'default'
      break
    default: {
      const _: '%future added value' = raw.assignmentSource
      throw new Error(`Query.runtimeResolved: unknown RuntimeAssignmentSource: ${String(_)}`)
    }
  }
  let resolved: RuntimeAssignment['resolved']
  switch (raw.resolved.__typename) {
    case 'RuntimeAssignmentLane':
      resolved = { kind: 'lane', id: raw.resolved.laneId }
      break
    case 'RuntimeAssignmentMissing':
      resolved = { kind: 'missing', id: null }
      break
    case 'RuntimeAssignmentUnavailable':
      resolved = {
        kind: 'unavailable',
        id: raw.resolved.runtimeId,
        reason: {
          kind: 'missing_catalog_model',
          message: raw.resolved.message,
          provider_id: raw.resolved.providerId,
          provider_label: raw.resolved.providerLabel,
          model_id: raw.resolved.modelId,
        },
      }
      break
    default: {
      const _: '%other' = raw.resolved.__typename
      throw new Error(`Query.runtimeResolved: unknown RuntimeAssignmentResolution: ${String(_)}`)
    }
  }
  return {
    keeper: raw.keeper,
    assignment_source,
    resolved,
  }
}

export interface RelayRuntimeResolvedInput {
  readonly generatedAt: string
  readonly configPath: string | null | undefined
  readonly defaultRoute: string | null | undefined
  readonly spareLane: string | null | undefined
  readonly defaultRuntime: RelayRuntimeResolvedRuntime | null | undefined
  readonly runtimes: readonly RelayRuntimeResolvedRuntime[]
  readonly lanes: RuntimeResolvedQuery$data['runtimeResolved']['lanes']
  readonly exactLanes: RuntimeResolvedQuery$data['runtimeResolved']['exactLanes']
  readonly assignments: RuntimeResolvedQuery$data['runtimeResolved']['assignments']
  readonly media: RuntimeResolvedQuery$data['runtimeResolved']['media']
  readonly reviewModelCatalog: RuntimeResolvedQuery$data['runtimeResolved']['reviewModelCatalog']
}

export function mapRelayRuntimeResolved(
  raw: RelayRuntimeResolvedInput | null | undefined,
): Result<RuntimeResolvedPayload, ApiError> {
  if (!raw || !Array.isArray(raw.runtimes as unknown) || !Array.isArray(raw.lanes as unknown) || !Array.isArray(raw.assignments as unknown)) {
    return err(decodeError('Query.runtimeResolved 응답 형식이 잘못되었습니다.'))
  }
  try {
    const defaultRuntime = raw.defaultRuntime
      ? mapRuntimeResolution(raw.defaultRuntime).runtime
      : null
    const runtimes: RuntimeResolution[] = []
    const provider_admission: RuntimeProviderAdmission[] = []
    for (const item of raw.runtimes) {
      const mapped = mapRuntimeResolution(item)
      runtimes.push(mapped.runtime)
      if (mapped.providerAdmission) {
        provider_admission.push(mapped.providerAdmission)
      }
    }
    const lanes: RuntimeResolvedPayload['lanes'][number][] = raw.lanes.map((lane) => ({
      id: lane.laneId,
      declared: lane.declared,
      runtime_ids: [...lane.runtimeIds],
      order: laneOrderOf(lane.order),
    }))
    const exact_lanes = mapExactLanes(raw.exactLanes)
    const assignments = raw.assignments.map(mapAssignment)
    const review_model_catalog = {
      families: raw.reviewModelCatalog.families.map((family) => ({
        model_identity: family.modelIdentity,
        variant_model_ids: [...family.variantModelIds],
      })),
      unspecified_models: [...raw.reviewModelCatalog.unspecifiedModels],
    }
    return ok({
      generated_at_iso: raw.generatedAt,
      config_path: raw.configPath ?? null,
      default_route: raw.defaultRoute ?? null,
      spare_lane: raw.spareLane ?? null,
      default_runtime: defaultRuntime,
      runtimes,
      lanes,
      exact_lanes,
      assignments,
      review_model_catalog,
      media: {
        vision_reader: raw.media?.visionReader ?? null,
        image_generator: raw.media?.imageGenerator ?? null,
      },
      ...(provider_admission.length > 0 ? { provider_admission } : {}),
    })
  } catch (cause) {
    return err(decodeError(cause instanceof Error ? cause.message : String(cause)))
  }
}

export async function fetchRuntimeResolvedRelay(
  signal: AbortSignal,
): Promise<Result<RuntimeResolvedPayload, ApiError>> {
  const res = await fetchRelayQuery<RuntimeResolvedQuery>(
    runtimeResolvedQuery,
    {},
    { signal },
  )
  if (!res.ok) return res
  const payload = res.value.runtimeResolved
  if (!payload || !Array.isArray(payload.runtimes as unknown)) {
    return err(decodeError('Query.runtimeResolved 응답이 비어 있습니다.'))
  }
  const defaultRuntime = payload.defaultRuntime
    ? readInlineData<RuntimeResolvedRuntime_runtime$key>(
        runtimeResolvedRuntimeFragment,
        payload.defaultRuntime,
      )
    : null
  const runtimes = payload.runtimes.map((ref) =>
    readInlineData<RuntimeResolvedRuntime_runtime$key>(
      runtimeResolvedRuntimeFragment,
      ref,
    ),
  )
  return mapRelayRuntimeResolved({
    generatedAt: payload.generatedAt,
    configPath: payload.configPath,
    defaultRoute: payload.defaultRoute,
    spareLane: payload.spareLane,
    defaultRuntime,
    runtimes,
    lanes: payload.lanes,
    exactLanes: payload.exactLanes,
    assignments: payload.assignments,
    media: payload.media,
    reviewModelCatalog: payload.reviewModelCatalog,
  })
}
