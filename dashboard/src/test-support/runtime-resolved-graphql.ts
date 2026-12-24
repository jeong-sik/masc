/**
 * Test helper for mocking Relay `RuntimeResolvedQuery` (`Query.runtimeResolved`)
 * responses from existing REST-shaped runtime-resolved fixtures.
 */
import { parseGraphqlRequest } from './graphql-request'

export function isRuntimeResolvedGqlUrl(url: string): boolean {
  return parseGraphqlRequest(url)?.op === 'RuntimeResolvedQuery'
}

function asRecord(v: unknown): Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
    ? (v as Record<string, unknown>)
    : {}
}

function upperEnum(v: unknown, fallback: string): string {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim().toUpperCase() : fallback
}

function toAdmissionScopeEnum(v: unknown): string {
  if (v === 'process_admission_account' || v === 'ADMISSION_ACCOUNT') return 'ADMISSION_ACCOUNT'
  return 'ENDPOINT_CREDENTIAL'
}

function toGqlRuntime(
  raw: unknown,
  admissionByRuntimeId: ReadonlyMap<string, Record<string, unknown>>,
): Record<string, unknown> {
  const r = asRecord(raw)
  const runtimeId = String(r.runtimeId ?? r.id ?? '')
  const caps = asRecord(r.capabilities)
  const supportsImageInput = Boolean(
    r.supportsImageInput ?? r.supports_image_input ?? caps.supports_image_input ?? caps.vision_input ?? r.vision_input ?? false,
  )
  const supportsImageOutput = Boolean(
    r.supportsImageOutput ?? r.supports_image_output ?? caps.supports_image_output ?? caps.image_output ?? r.image_output ?? false,
  )
  const standingRaw = asRecord(r.standing)
  const untilNum = typeof standingRaw.until === 'number' ? standingRaw.until : null
  const untilBy = typeof standingRaw.until_by === 'string' ? standingRaw.until_by : null
  const standingUntil =
    standingRaw.until && typeof standingRaw.until === 'object'
      ? standingRaw.until
      : untilNum !== null && untilBy !== null
        ? { at: untilNum, by: upperEnum(untilBy, 'PROVIDER') }
        : null

  const quotaRestRaw = r.quotaRest ?? r.quota_rest
  const quotaRest =
    quotaRestRaw && typeof quotaRestRaw === 'object'
      ? {
          cause: upperEnum((quotaRestRaw as Record<string, unknown>).cause, 'USAGE_READ'),
          resetStated: Boolean(
            (quotaRestRaw as Record<string, unknown>).resetStated
              ?? (quotaRestRaw as Record<string, unknown>).reset_stated
              ?? false,
          ),
          until: Number((quotaRestRaw as Record<string, unknown>).until ?? 0),
        }
      : null

  const failedRaw = r.failedAttempt ?? r.failed_attempt
  const failedAttempt =
    failedRaw && typeof failedRaw === 'object'
      ? {
          notedAt: Number(
            (failedRaw as Record<string, unknown>).notedAt
              ?? (failedRaw as Record<string, unknown>).noted_at
              ?? 0,
          ),
          failure: upperEnum((failedRaw as Record<string, unknown>).failure, 'SERVER_ERROR'),
          recordedBy: String(
            (failedRaw as Record<string, unknown>).recordedBy
              ?? (failedRaw as Record<string, unknown>).recorded_by
              ?? '',
          ),
        }
      : null

  const lastSuccessRaw = r.last_success
  const lastAnsweredAt =
    typeof r.lastAnsweredAt === 'number'
      ? r.lastAnsweredAt
      : lastSuccessRaw && typeof lastSuccessRaw === 'object' && typeof (lastSuccessRaw as Record<string, unknown>).at === 'number'
        ? (lastSuccessRaw as Record<string, unknown>).at
        : null

  const admRaw = admissionByRuntimeId.get(runtimeId) ?? (r.admission && typeof r.admission === 'object' ? asRecord(r.admission) : null)
  const apiMaxConcurrent = typeof r.api_max_concurrent === 'number' ? r.api_max_concurrent : null
  let admission: Record<string, unknown> | null = null
  if (admRaw) {
    const slotsRaw = admRaw.slots ?? admRaw.snapshot
    const slots =
      slotsRaw && typeof slotsRaw === 'object'
        ? {
            maxSlots: Number((slotsRaw as Record<string, unknown>).maxSlots ?? (slotsRaw as Record<string, unknown>).max_slots ?? 0),
            active: Number((slotsRaw as Record<string, unknown>).active ?? 0),
            available: Number((slotsRaw as Record<string, unknown>).available ?? 0),
            queueLength: Number((slotsRaw as Record<string, unknown>).queueLength ?? (slotsRaw as Record<string, unknown>).queue_length ?? 0),
          }
        : null
    const declaredMax = admRaw.declaredMax ?? admRaw.declared_max ?? apiMaxConcurrent ?? null
    admission = {
      scope: toAdmissionScopeEnum(admRaw.scope),
      declaredMax,
      enforcedForRuntime: Boolean(admRaw.enforcedForRuntime ?? admRaw.enforced_for_runtime ?? (declaredMax !== null)),
      slots,
    }
  } else if (apiMaxConcurrent !== null) {
    admission = {
      scope: 'ENDPOINT_CREDENTIAL',
      declaredMax: apiMaxConcurrent,
      enforcedForRuntime: true,
      slots: null,
    }
  }

  const credentialState = upperEnum(r.credentialState ?? r.credential_state, 'CONFIGURED')
  const credentialReady =
    typeof r.credentialReady === 'boolean'
      ? r.credentialReady
      : typeof r.credential_ready === 'boolean'
        ? r.credential_ready
        : credentialState === 'CONFIGURED'
          || credentialState === 'NOT_REQUIRED'
          || credentialState === 'CLIENT_MANAGED'
  const model = String(r.model ?? '')
  const declaredReasoningEffort = (r.declaredReasoningEffort ?? r.declared_reasoning_effort ?? null) as string | null
  const reviewRaw =
    r.reviewModel && typeof r.reviewModel === 'object'
      ? asRecord(r.reviewModel)
      : r.review_model && typeof r.review_model === 'object'
        ? asRecord(r.review_model)
        : null
  const trimmedModel = model.trim()
  const lowerModel = trimmedModel.toLowerCase()
  const defaultReviewModel = {
    modelIdentity: lowerModel,
    displayLabel: declaredReasoningEffort ? `${trimmedModel} ${declaredReasoningEffort}` : trimmedModel,
    effectiveEffort: declaredReasoningEffort,
    isAntigravity: false,
    status: !trimmedModel || lowerModel === 'default' || lowerModel === 'auto' ? 'MODEL_UNSPECIFIED' : 'ELIGIBLE',
  }
  const reviewModel = reviewRaw
    ? {
        modelIdentity: String(reviewRaw.modelIdentity ?? reviewRaw.model_identity ?? defaultReviewModel.modelIdentity),
        displayLabel: String(reviewRaw.displayLabel ?? reviewRaw.display_label ?? defaultReviewModel.displayLabel),
        effectiveEffort: (reviewRaw.effectiveEffort ?? reviewRaw.effective_effort ?? null) as string | null,
        isAntigravity: Boolean(reviewRaw.isAntigravity ?? reviewRaw.is_antigravity ?? false),
        status: upperEnum(reviewRaw.status, defaultReviewModel.status),
      }
    : defaultReviewModel

  return {
    runtimeId,
    provider: String(r.provider ?? ''),
    providerId: String(r.providerId ?? r.provider_id ?? r.provider ?? ''),
    model,
    // Like the other fields, a fixture that leaves the table out gets the
    // common case: a model no `efforts` list expands is its own table. A test
    // about expanded ids sets it.
    modelTableId: String(r.modelTableId ?? r.model_table_id ?? r.model ?? ''),
    bindingTableKey: r.bindingTableKey ?? r.binding_table_key ?? null,
    // The common case again: an Agent Core runtime is an HTTP slot. A test
    // about official clients sets `exact_slot_kind: 'cli'`.
    exactSlotKind: upperEnum(r.exactSlotKind ?? r.exact_slot_kind, 'HTTP'),
    declaredReasoningEffort,
    exactBodyDeadlineMissing: (r.exactBodyDeadlineMissing ?? r.exact_body_deadline_missing) !== false,
    effectiveMaxContext: Number(r.effectiveMaxContext ?? r.effective_max_context ?? 128_000),
    maxContextSource: String(r.maxContextSource ?? r.max_context_source ?? 'capability'),
    maxOutputTokens: r.maxOutputTokens ?? r.max_output_tokens ?? null,
    isLocal: Boolean(r.isLocal ?? r.is_local ?? false),
    isDefault: Boolean(r.isDefault ?? r.is_default ?? false),
    credentialState,
    credentialReady,
    reviewModel,
    supportsImageInput,
    supportsImageOutput,
    lastAnsweredAt,
    quotaRest,
    failedAttempt,
    standing: {
      state: upperEnum(standingRaw.state, 'UNVERIFIED'),
      cause: standingRaw.cause ? upperEnum(standingRaw.cause, 'PROVIDER') : null,
      until: standingUntil,
    },
    accountFactNotedAt: r.accountFactNotedAt ?? r.account_fact_noted_at ?? null,
    admission,
  }
}

export function runtimeResolvedGqlBody(fixture: Record<string, unknown> = {}): {
  readonly data: { readonly runtimeResolved: Record<string, unknown> }
} {
  const admissionMap = new Map<string, Record<string, unknown>>()
  const rawAdmissions = Array.isArray(fixture.provider_admission) ? fixture.provider_admission : []
  for (const row of rawAdmissions) {
    const rec = asRecord(row)
    const id = typeof rec.runtime_id === 'string' ? rec.runtime_id : null
    if (id && rec.admission && typeof rec.admission === 'object') {
      admissionMap.set(id, asRecord(rec.admission))
    }
  }

  const rawRuntimes = Array.isArray(fixture.runtimes) ? fixture.runtimes : []
  const runtimes = rawRuntimes.map((rt) => toGqlRuntime(rt, admissionMap))
  const defaultRuntime =
    fixture.defaultRuntime
      ? toGqlRuntime(fixture.defaultRuntime, admissionMap)
      : fixture.default_runtime
        ? toGqlRuntime(fixture.default_runtime, admissionMap)
        : null

  const rawLanes = Array.isArray(fixture.lanes) ? fixture.lanes : []
  const lanes = rawLanes.map((l) => {
    const rec = asRecord(l)
    return {
      laneId: String(rec.laneId ?? rec.id ?? ''),
      declared: Boolean(rec.declared ?? true),
      runtimeIds: Array.isArray(rec.runtimeIds)
        ? rec.runtimeIds
        : Array.isArray(rec.runtime_ids)
          ? rec.runtime_ids
          : [],
      order: upperEnum(rec.order, 'FIXED'),
    }
  })

  const rawExact = asRecord(fixture.exactLanes ?? fixture.exact_lanes)
  const exactLanes =
    rawExact.__typename
      ? rawExact
      : rawExact.state === 'unavailable'
        ? { __typename: 'RuntimeExactLanesUnavailable', reason: String(rawExact.reason ?? 'unavailable') }
        : {
            __typename: 'RuntimeExactLanesRead',
            lanes: Array.isArray(rawExact.lanes)
              ? rawExact.lanes.map((l) => {
                  const rec = asRecord(l)
                  return {
                    laneId: String(rec.laneId ?? rec.id ?? ''),
                    runtimeIds: Array.isArray(rec.runtimeIds)
                      ? rec.runtimeIds
                      : Array.isArray(rec.runtime_ids)
                        ? rec.runtime_ids
                        : [],
                  }
                })
              : [],
          }

  const rawAssignments = Array.isArray(fixture.assignments) ? fixture.assignments : []
  const assignments = rawAssignments.map((a) => {
    const rec = asRecord(a)
    const res = asRecord(rec.resolved)
    let resolved: Record<string, unknown>
    if (res.__typename) {
      resolved = res
    } else if (res.kind === 'unavailable') {
      const reason = asRecord(res.reason)
      resolved = {
        __typename: 'RuntimeAssignmentUnavailable',
        runtimeId: String(res.id ?? ''),
        message: String(reason.message ?? 'unavailable'),
        providerId: String(reason.provider_id ?? ''),
        providerLabel: String(reason.provider_label ?? ''),
        modelId: String(reason.model_id ?? ''),
      }
    } else if (res.kind === 'missing') {
      resolved = { __typename: 'RuntimeAssignmentMissing', missing: true }
    } else {
      resolved = { __typename: 'RuntimeAssignmentLane', laneId: String(res.id ?? '') }
    }
    return {
      keeper: String(rec.keeper ?? ''),
      assignmentSource: upperEnum(rec.assignmentSource ?? rec.assignment_source, 'DEFAULT'),
      resolved,
    }
  })

  const catalogRaw = asRecord(fixture.reviewModelCatalog ?? fixture.review_model_catalog)
  const rawFamilies = Array.isArray(catalogRaw.families) ? catalogRaw.families : []
  const families = rawFamilies.map((f) => {
    const rec = asRecord(f)
    return {
      modelIdentity: String(rec.modelIdentity ?? rec.model_identity ?? ''),
      variantModelIds: Array.isArray(rec.variantModelIds)
        ? rec.variantModelIds
        : Array.isArray(rec.variant_model_ids)
          ? rec.variant_model_ids
          : [],
    }
  })
  const unspecifiedModels = Array.isArray(catalogRaw.unspecifiedModels)
    ? catalogRaw.unspecifiedModels
    : Array.isArray(catalogRaw.unspecified_models)
      ? catalogRaw.unspecified_models
      : ['default', 'auto']

  const mediaRaw = asRecord(fixture.media)
  return {
    data: {
      runtimeResolved: {
        generatedAt: String(
          fixture.generatedAt ?? fixture.generated_at_iso ?? fixture.generated_at ?? '2026-12-01T00:00:00Z',
        ),
        configPath: (fixture.configPath ?? fixture.config_path ?? 'config/runtime.toml') as string | null,
        defaultRoute: (fixture.defaultRoute ?? fixture.default_route ?? null) as string | null,
        spareLane: (fixture.spareLane ?? fixture.spare_lane ?? null) as string | null,
        defaultRuntime,
        runtimes,
        lanes,
        exactLanes,
        assignments,
        media: {
          visionReader: (mediaRaw.visionReader ?? mediaRaw.vision_reader ?? null) as string | null,
          imageGenerator: (mediaRaw.imageGenerator ?? mediaRaw.image_generator ?? null) as string | null,
        },
        reviewModelCatalog: {
          families,
          unspecifiedModels,
        },
      },
    },
  }
}
