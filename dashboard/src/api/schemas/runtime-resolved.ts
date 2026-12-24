// Resolved runtime schema — schema-at-boundary for `GET /api/v1/runtime/resolved`.
//
// Bugs #14/#15/#36: the dashboard previously derived "what runtime/model is
// applied" from divergent projections (a raw runtime.toml re-parse, the
// assignments-only Query.runtimeDefaults listing, and a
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
  picklist,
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

// The runtime's standing (lib/runtime/runtime_standing.mli, RFC
// quotas-says-who-works-what-is-usable-and-when-limits-free D4): the state the
// proven verdict gives, the cause of a block or a deferral, and when the last
// rest that holds it ends and who set that time. The dashboard draws it and
// decides nothing of its own.
// The accounts read (runtime-accounts.ts) and the runtime types read the
// same lists.
export const STANDING_STATES = ['blocked_account', 'deferred', 'blocked', 'verified', 'unverified'] as const
export const STANDING_CAUSES = [
  'rate',
  'window',
  'payment',
  'credential',
  'provider',
  'connection',
  'request',
  'key_missing',
] as const
export const STANDING_UNTIL_BY = ['provider', 'masc'] as const

const RuntimeStandingSchema = object({
  state: picklist(STANDING_STATES),
  cause: nullable(picklist(STANDING_CAUSES)),
  until: nullable(number()),
  until_by: nullable(picklist(STANDING_UNTIL_BY)),
})

// The last answer this server process saw on the runtime: when the call that
// answered started (null when its caller did not say) and when it answered.
const RuntimeLastSuccessSchema = object({
  started_at: nullable(number()),
  at: number(),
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

const RuntimeReviewModelStatusSchema = union([
  literal('eligible'),
  literal('model_unspecified'),
  literal('model_unsupported'),
  literal('effort_invalid'),
])

const RuntimeReviewModelSchema = object({
  model_identity: string(),
  display_label: string(),
  effective_effort: nullable(string()),
  is_antigravity: boolean(),
  status: RuntimeReviewModelStatusSchema,
})

const RuntimeReviewModelFamilySchema = object({
  model_identity: string(),
  variant_model_ids: array(string()),
})

const RuntimeReviewModelCatalogSchema = object({
  families: array(RuntimeReviewModelFamilySchema),
  unspecified_models: array(string()),
})

const RuntimeMediaOverridesSchema = object({
  vision_reader: optional(nullable(string())),
  image_generator: optional(nullable(string())),
})

const RuntimeResolutionSchema = object({
  id: string(),
  // Display name. provider_id is the [providers.<id>] key
  // (server_dashboard_runtime_resolved_json.ml).
  provider: string(),
  provider_id: string(),
  model: string(),
  // The [models.<id>] table the runtime's model comes from, before efforts expand it.
  model_table_id: string(),
  binding_table_key: optional(nullable(string())),
  effective_max_context: number(),
  max_context_source: MaxContextSourceSchema,
  api_max_concurrent: optional(nullable(number())),
  max_output_tokens: nullable(number()),
  is_local: boolean(),
  is_default: boolean(),
  credential_state: optional(RuntimeCredentialStateSchema),
  credential_ready: optional(boolean()),
  review_model: optional(RuntimeReviewModelSchema),
  quota_rest: nullable(RuntimeQuotaRestSchema),
  // When the account last said the cause that blocks it.
  account_fact_noted_at: nullable(number()),
  capabilities: optional(nullable(RuntimeCapabilitiesSchema)),
  supports_image_input: optional(boolean()),
  supports_image_output: optional(boolean()),
  vision_input: optional(boolean()),
  image_output: optional(boolean()),
  // Facts kept apart from quota_rest by the server: this process's own 429
  // observation (until when, when the provider stated a wait), and the last
  // failed attempt. An absent field is an unknown fact and stays absent; it is
  // never read as "healthy".
  rate_limited: optional(boolean()),
  rate_limit_resets_at: optional(nullable(number())),
  failed_attempt: optional(nullable(RuntimeFailedAttemptSchema)),
  standing: RuntimeStandingSchema,
  last_success: nullable(RuntimeLastSuccessSchema),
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

// The Exact lanes (the Librarian's, the Verifier's, a Lane Add-on's exact
// output) with the admitted runtime ids each walks, in the order its one
// `slots` list gives (RFC quotas D12). `unavailable` when the server could not read its registry: it
// is never read as no lanes.
const RuntimeExactLanesSchema = union([
  object({
    state: literal('read'),
    lanes: array(object({ id: string(), runtime_ids: array(string()) })),
  }),
  object({ state: literal('unavailable'), reason: string() }),
])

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

const providerAdmissionCount = pipe(number(), integer(), minValue(0))

const ProviderAdmissionScopeSchema = union([
  literal('process_endpoint_credential'),
  literal('process_admission_account'),
])

const ProviderAdmissionSnapshotSchema = object({
  max_slots: providerAdmissionCount,
  active: providerAdmissionCount,
  available: providerAdmissionCount,
  queue_length: providerAdmissionCount,
})

const RuntimeProviderAdmissionSchema = object({
  runtime_id: string(),
  admission: object({
    scope: ProviderAdmissionScopeSchema,
    declared_max: nullable(providerAdmissionCount),
    enforced_for_runtime: boolean(),
    snapshot: nullable(ProviderAdmissionSnapshotSchema),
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
  exact_lanes: RuntimeExactLanesSchema,
  assignments: array(RuntimeAssignmentSchema),
  review_model_catalog: optional(RuntimeReviewModelCatalogSchema),
  media: optional(nullable(RuntimeMediaOverridesSchema)),
  provider_admission: optional(array(RuntimeProviderAdmissionSchema)),
})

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
