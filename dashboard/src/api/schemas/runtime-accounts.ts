// Operator account schema — schema-at-boundary for the admin read
// `GET /api/v1/runtime/accounts` (lib/server/server_dashboard_runtime_resolved_json.ml
// build_accounts, RFC operator-quota-under-accounts §4.2).
//
// One row per provider account the runtime config uses, plus each account a
// usage report named that no runtime uses now. A row says where the account's
// credential lives (an environment variable name, a file path, a client home
// or a provider row: never the secret), which runtimes use it, and the usage
// windows its provider reported. `scope` (`account:N`) is numbered per
// response, so nothing joins on it: `runtime_ids` joins the runtime document
// and `scope_id` joins the usage history.
// Fields the route adds later are dropped on decode; a value the dashboard
// does not know (a unit, a source kind, a state) fails the whole read.

import { Schema } from '../../lib/wire-schema'
import { STANDING_CAUSES, STANDING_STATES, STANDING_UNTIL_BY } from './runtime-resolved'

const ModelGroupSchema = Schema.Struct({
  index: Schema.NonNegativeInt,
  count: Schema.Int.pipe(Schema.positive()),
}).pipe(Schema.filter(group => group.index < group.count, { description: 'Expected a valid model group position' }))

const ProviderUsageWindowSchema = Schema.Struct({
  limit_id: Schema.NullOr(Schema.String),
  model_group: Schema.optional(Schema.NullOr(ModelGroupSchema)),
  window: Schema.Union(
    Schema.Struct({ kind: Schema.Literal('five_hour') }),
    Schema.Struct({ kind: Schema.Literal('seven_day') }),
    Schema.Struct({ kind: Schema.Literal('duration_minutes'), minutes: Schema.Number }),
    Schema.Struct({ kind: Schema.Literal('provider_label'), label: Schema.String }),
  ),
  utilization: Schema.Union(
    Schema.Struct({ unit: Schema.Literal('fraction'), value: Schema.Number }),
    Schema.Struct({ unit: Schema.Literal('percent'), value: Schema.Number }),
    Schema.Struct({ unit: Schema.Literal('usd'), value: Schema.Number, limit: Schema.NullOr(Schema.Number) }),
    Schema.Struct({
      unit: Schema.Literal('credit_balance'),
      currency: Schema.String,
      total: Schema.NullOr(Schema.Number),
      remaining: Schema.Number,
    }),
    Schema.Struct({ unit: Schema.Literal('credit_unlimited') }),
    Schema.Struct({ unit: Schema.Literal('credit_overage'), in_use: Schema.Boolean }),
    Schema.Struct({ unit: Schema.Literal('credit_retracted') }),
  ),
  resets_at: Schema.NullOr(Schema.Number),
  observed_at: Schema.Number,
  source: Schema.String,
  role: Schema.Literal('gates_model_calls', 'counts_other_use', 'unclassified_limit'),
})

const ProviderUsageProviderSchema = Schema.Struct({
  id: Schema.String,
  display_name: Schema.String,
})

// Runtime_quota_window.source: a reference to where the credential lives.
const ProviderCredentialSourceSchema = Schema.Union(
  Schema.Struct({ kind: Schema.Literal('env'), name: Schema.String }),
  Schema.Struct({ kind: Schema.Literal('file'), path: Schema.String }),
  Schema.Struct({ kind: Schema.Literal('official_client_home'), client: Schema.String, home: Schema.String }),
  Schema.Struct({ kind: Schema.Literal('provider_row'), provider: Schema.String }),
)

// The best state among the account's runtimes (Runtime_credential_state).
const CredentialStateSchema = Schema.Literal(
  'configured',
  'not_required',
  'client_managed',
  'person_scoped',
  'missing',
  'unconfigured',
)

// The account's standing, from its runtimes' standings in the same read
// (RFC quotas-says-who-works-what-is-usable-and-when-limits-free D4). Null for
// an account no runtime uses now: there is nothing to judge.
const AccountStandingSchema = Schema.Struct({
  state: Schema.Literal(...STANDING_STATES),
  cause: Schema.NullOr(Schema.Literal(...STANDING_CAUSES)),
  until: Schema.NullOr(Schema.Number),
  until_by: Schema.NullOr(Schema.Literal(...STANDING_UNTIL_BY)),
})

const ProviderUsageScopeSchema = Schema.Struct({
  scope: Schema.String,
  scope_id: Schema.String,
  credential_source: ProviderCredentialSourceSchema,
  // Empty for an account a report named that no runtime uses now.
  runtime_ids: Schema.Array(Schema.String),
  credential_state: CredentialStateSchema,
  providers: Schema.Array(ProviderUsageProviderSchema),
  state: Schema.Literal('reported', 'reported_no_windows', 'not_reported_since_start'),
  // Present when state is reported_no_windows: the report that stated no window.
  observed_at: Schema.optional(Schema.Number),
  source: Schema.optional(Schema.String),
  windows: Schema.Array(ProviderUsageWindowSchema),
  standing: Schema.NullOr(AccountStandingSchema),
})

const RuntimeAccountsResponseSchema = Schema.Struct({
  generated_at_iso: Schema.String,
  source: Schema.String,
  provider_usage_windows_since: Schema.Number,
  provider_usage_windows: Schema.Array(ProviderUsageScopeSchema),
})

/** Throws a `WireParseError` that names the field that drifted. The decoded
 *  value is `RuntimeAccountsPayload` (workspaces/runtime/types.ts); the
 *  loader's `apiGet<RuntimeAccountsPayload>` checks the two agree. */
export const parseRuntimeAccountsResponse = Schema.decodeUnknownSync(RuntimeAccountsResponseSchema)
