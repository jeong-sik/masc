// Resolved runtime schema — schema-at-boundary for `GET /api/v1/runtime/resolved`.
//
// Bugs #14/#15/#36: the dashboard previously derived "what runtime/model is
// applied" from divergent projections (a raw runtime.toml re-parse, the
// assignments-only /api/v1/dashboard/runtime-defaults listing, and a
// hand-rolled fallback that faked runtime-provider catalog fields from that
// listing). This is the single resolved document instead: effective
// max-context plus the declaration scope or capability provenance that
// produced it (see lib/runtime/runtime.mli `resolve_max_context_of_runtime`),
// every configured lane, and the full keeper fleet joined against
// [runtime.assignments] with the [runtime].default rider made explicit
// (assignment_source: "explicit" | "default"). No fabricated defaults: an
// unresolved runtime config surfaces null/[] rather than a synthesized value.

import {
  array,
  boolean,
  integer,
  minValue,
  literal,
  nullable,
  number,
  object,
  optional,
  pipe,
  string,
  union,
  type BaseIssue,
  type InferOutput,
} from 'valibot'
import { parseOrThrow, SchemaDriftError } from './drift-error'

const MaxContextSourceSchema = union([
  literal('override'),
  literal('capability'),
  literal('override_clamped_by_capability'),
  literal('provider_override'),
  literal('binding_override'),
  literal('provider_override_clamped_by_capability'),
  literal('binding_override_clamped_by_capability'),
])

// Why this runtime's credential scope rests on quota, as the server's quota
// table holds it: the provider refused payment, refused on quota, or a usage
// read found the window spent. `until` is the provider's reset when
// `reset_stated`, otherwise the time the server calls the scope again.
const RuntimeQuotaRestSchema = object({
  cause: union([
    literal('payment_refused'),
    literal('provider_quota_refused'),
    literal('usage_read'),
  ]),
  reset_stated: boolean(),
  until: number(),
})

// The last attempt on a runtime that failed without answering
// (lib/runtime/runtime_candidate_backpressure_state.ml attempt_failure). The
// lane walk tries this runtime after the candidates that answered; only an
// answer clears it. `recorded_by` is the Keeper whose attempt failed.
const RuntimeAttemptFailureSchema = union([
  literal('server_error'),
  literal('provider_capacity'),
  literal('network_transient'),
  literal('provider_timeout'),
])

const RuntimeFailedAttemptSchema = object({
  noted_at: number(),
  failure: RuntimeAttemptFailureSchema,
  recorded_by: string(),
})

const RuntimeCapabilitiesSchema = object({
  supports_image_input: optional(boolean()),
  supports_image_output: optional(boolean()),
  vision_input: optional(boolean()),
  image_output: optional(boolean()),
})

const RuntimeCredentialStateSchema = union([
  literal('configured'),
  literal('not_required'),
  literal('client_managed'),
  literal('person_scoped'),
  literal('missing'),
  literal('unconfigured'),
])

const RuntimeMediaOverridesSchema = object({
  vision_reader: optional(nullable(string())),
  image_generator: optional(nullable(string())),
})

const RuntimeResolutionSchema = object({
  id: string(),
  // Display name. Joins against usage scopes use provider_id, the
  // [providers.<id>] key (server_dashboard_runtime_resolved_json.ml).
  provider: string(),
  provider_id: string(),
  model: string(),
  effective_max_context: number(),
  max_context_source: MaxContextSourceSchema,
  api_max_concurrent: optional(nullable(number())),
  max_output_tokens: nullable(number()),
  is_local: boolean(),
  is_default: boolean(),
  credential_state: optional(RuntimeCredentialStateSchema),
  quota_rest: nullable(RuntimeQuotaRestSchema),
  quota_scope: optional(nullable(string())),
  capabilities: optional(nullable(RuntimeCapabilitiesSchema)),
  supports_image_input: optional(boolean()),
  supports_image_output: optional(boolean()),
  vision_input: optional(boolean()),
  image_output: optional(boolean()),
  // Facts kept apart from quota_rest by the server: a refused credential
  // (since when), this process's own 429 observation (until when, when the
  // provider stated a wait), and the last failed attempt. An absent field is
  // an unknown fact and stays absent; it is never read as "healthy".
  credential_refused_at: optional(nullable(number())),
  rate_limited: optional(boolean()),
  rate_limit_resets_at: optional(nullable(number())),
  failed_attempt: optional(nullable(RuntimeFailedAttemptSchema)),
})

const RuntimeLaneOrderSchema = union([literal('fixed'), literal('spread_by_keeper')])

const RuntimeLaneSchema = object({
  id: string(),
  declared: boolean(),
  // The lane as declared, head first: the base order a fresh cycle walks (or
  // rotates per keeper when order === 'spread_by_keeper').
  runtime_ids: array(string()),
  order: optional(RuntimeLaneOrderSchema),
})

const ResolvedAssignmentTargetSchema = union([
  object({
    kind: union([literal('lane'), literal('missing')]),
    id: nullable(string()),
  }),
  object({
    kind: literal('unavailable'),
    id: string(),
    reason: object({
      kind: literal('missing_catalog_model'),
      message: string(),
      provider_id: string(),
      provider_label: string(),
      model_id: string(),
    }),
  }),
])

const RuntimeAssignmentSchema = object({
  keeper: string(),
  assignment_source: union([literal('explicit'), literal('default')]),
  resolved: ResolvedAssignmentTargetSchema,
})

const ProviderUsageWindowSchema = object({
  limit_id: nullable(string()),
  window: union([
    object({ kind: literal('five_hour') }),
    object({ kind: literal('seven_day') }),
    object({ kind: literal('duration_minutes'), minutes: number() }),
    object({ kind: literal('provider_label'), label: string() }),
  ]),
  utilization: union([
    object({ unit: literal('fraction'), value: number() }),
    object({ unit: literal('percent'), value: number() }),
    object({ unit: literal('usd'), value: number(), limit: nullable(number()) }),
    object({ unit: literal('credit_balance'), currency: string(), total: nullable(number()), remaining: number() }),
    object({ unit: literal('credit_unlimited') }),
    object({ unit: literal('credit_overage'), in_use: boolean() }),
    object({ unit: literal('credit_retracted') }),
  ]),
  resets_at: nullable(number()),
  observed_at: number(),
  source: string(),
  role: union([
    literal('gates_model_calls'),
    literal('counts_other_use'),
    literal('unclassified_limit'),
  ]),
})

const ProviderUsageProviderSchema = object({
  id: string(),
  display_name: string(),
})

const ProviderUsageScopeSchema = object({
  scope: string(),
  // Join key for provider-usage-history rows; `scope` is a response-local label.
  scope_id: optional(string()),
  credential_state: optional(RuntimeCredentialStateSchema),
  providers: array(ProviderUsageProviderSchema),
  state: union([literal('reported'), literal('reported_no_windows'), literal('not_reported_since_start')]),
  observed_at: optional(number()),
  source: optional(string()),
  windows: array(ProviderUsageWindowSchema),
})

const providerAdmissionCount = pipe(number(), integer(), minValue(0))

const RuntimeProviderAdmissionSchema = object({
  runtime_id: string(),
  admission: object({
    scope: literal('process_endpoint_credential'),
    declared_max: nullable(providerAdmissionCount),
    enforced_for_runtime: boolean(),
    snapshot: nullable(object({
      max_slots: providerAdmissionCount,
      active: providerAdmissionCount,
      available: providerAdmissionCount,
      queue_length: providerAdmissionCount,
    })),
  }),
})

const RuntimeResolvedResponseSchema = object({
  generated_at_iso: optional(string()),
  source: optional(string()),
  config_path: nullable(string()),
  default_route: nullable(string()),
  default_runtime: nullable(RuntimeResolutionSchema),
  runtimes: array(RuntimeResolutionSchema),
  lanes: array(RuntimeLaneSchema),
  assignments: array(RuntimeAssignmentSchema),
  media: optional(nullable(RuntimeMediaOverridesSchema)),
  provider_usage_windows_since: optional(number()),
  provider_usage_windows: optional(array(ProviderUsageScopeSchema)),
  provider_admission: optional(array(RuntimeProviderAdmissionSchema)),
})

export type MaxContextSource = InferOutput<typeof MaxContextSourceSchema>
export type RuntimeCredentialState = InferOutput<typeof RuntimeCredentialStateSchema>
export type RuntimeCapabilities = InferOutput<typeof RuntimeCapabilitiesSchema>
export type RuntimeMediaOverrides = InferOutput<typeof RuntimeMediaOverridesSchema>
export type RuntimeResolution = InferOutput<typeof RuntimeResolutionSchema>
export type RuntimeAttemptFailure = InferOutput<typeof RuntimeAttemptFailureSchema>
export type RuntimeFailedAttempt = InferOutput<typeof RuntimeFailedAttemptSchema>
export type RuntimeLaneSnapshot = InferOutput<typeof RuntimeLaneSchema>
export type ResolvedAssignmentTarget = InferOutput<typeof ResolvedAssignmentTargetSchema>
export type RuntimeAssignment = InferOutput<typeof RuntimeAssignmentSchema>
export type ProviderUsageScope = InferOutput<typeof ProviderUsageScopeSchema>
export type ProviderUsageWindow = InferOutput<typeof ProviderUsageWindowSchema>
export type RuntimeProviderAdmission = InferOutput<typeof RuntimeProviderAdmissionSchema>
export type RuntimeResolvedResponse = InferOutput<typeof RuntimeResolvedResponseSchema>

export class RuntimeResolvedSchemaDriftError extends SchemaDriftError {
  constructor(issues: readonly BaseIssue<unknown>[]) {
    super('runtime_resolved', issues)
  }
}

export function parseRuntimeResolvedResponse(data: unknown): RuntimeResolvedResponse {
  return parseOrThrow(RuntimeResolvedSchemaDriftError, RuntimeResolvedResponseSchema, data)
}
