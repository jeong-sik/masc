import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { OBSERVER_INSTANCE_HEADER, readObserverIdleTimeout } from '../../lib/observer-protocol'
import { isWindowCurrentlySpent } from '../../lib/quota-window'
import { decodeCachedInput, type CachedInputMetric } from '../../lib/cached-input'
import { transientReadStatus } from '../../lib/http-read'
import { isSseResponse, readSse, scheduleSseRetry } from '../../lib/sse-reader'
import type { Result } from '../../lib/result'
import type { AskQuestionItem } from '../work/types'
import {
  describeWireType,
  expectOptionalArrayField,
  expectOptionalRecordArrayField,
  expectOptionalStringArrayField,
  expectRequiredStringField,
  expectWireRecord,
  isJsonRecord,
} from '../../lib/wire-decode'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  getObserverSseInstanceId,
  observerFrame,
  isEpochCurrent,
  observedAbsent,
  observedUnreported,
  observedValue,
  resolveWorkspaceUrl,
  type ApiError,
  type Observed,
  type ObserverFrame,
} from '../../core'
import {
  fetchLaneRunDetailGql,
  fetchLaneRunsPageGql,
  type LaneRunRecord,
  type LaneRunsQuery,
  type LaneRunsResponse,
} from '../../api/dashboard-exact-lane-runs'
import { holdsCallsBack } from './standing-view'
import { fetchRuntimeResolvedRelay } from './runtime-resolved-relay'
import type {
  RuntimeProviderAdmission,
  STANDING_CAUSES,
  STANDING_STATES,
  STANDING_UNTIL_BY,
} from '../../api/schemas/runtime-resolved'

export type { ProviderUsageHistoryPoint, ProviderUsageHistoryResponse } from '../../api/provider-usage-history'

export type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'

export type RuntimeSubroute = 'quotas' | 'efficiency' | 'lanes' | 'config' | 'tools' | 'prompts' | 'addons'

export function normalizeRuntimeSubroute(raw: string): RuntimeSubroute {
  const cleaned = raw.trim().toLowerCase()
  if (cleaned === 'efficiency' || cleaned === 'lanes' || cleaned === 'config' || cleaned === 'tools' || cleaned === 'prompts' || cleaned === 'addons') {
    return cleaned
  }
  return 'quotas'
}

// ── Wire Types (authoritative OCaml schemas per #36 & wire_runtime.mli) ──

export type ProviderUsageWindowKind =
  | { readonly kind: 'five_hour' }
  | { readonly kind: 'seven_day' }
  | { readonly kind: 'duration_minutes'; readonly minutes: number }
  | { readonly kind: 'provider_label'; readonly label: string }

export type RuntimeCredentialState =
  | 'configured'
  | 'not_required'
  | 'client_managed'
  | 'person_scoped'
  | 'missing'
  | 'unconfigured'

export type ProviderUsageUtilization =
  | { readonly unit: 'fraction'; readonly value: number }
  | { readonly unit: 'percent'; readonly value: number }
  | { readonly unit: 'usd'; readonly value: number; readonly limit: number | null }
  | { readonly unit: 'credit_balance'; readonly currency: string; readonly total: number | null; readonly remaining: number }
  | { readonly unit: 'credit_unlimited' }
  | { readonly unit: 'credit_overage'; readonly in_use: boolean }
  | { readonly unit: 'credit_retracted' }

export interface ProviderUsageWindow {
  readonly limit_id: string | null
  /** Local to one provider report. Absent on older servers and null for ungrouped limits. */
  readonly model_group?: { readonly index: number; readonly count: number } | null
  readonly window: ProviderUsageWindowKind
  readonly utilization: ProviderUsageUtilization
  readonly resets_at: number | null
  readonly observed_at: number
  readonly source: string
  readonly role: 'gates_model_calls' | 'counts_other_use' | 'unclassified_limit'
}

/** The standing the server gives a runtime or an account (RFC
 *  quotas-says-who-works-what-is-usable-and-when-limits-free D4). */
export type StandingState = (typeof STANDING_STATES)[number]

/** Why a runtime or an account is blocked or deferred. `request` on a
 *  `blocked_account` is every request refused; elsewhere it is a refused request. */
export type StandingCause = (typeof STANDING_CAUSES)[number]

export interface RuntimeStanding {
  readonly state: StandingState
  /** Null unless the state is a block or a deferral. */
  readonly cause: StandingCause | null
  /** When the last rest that holds it ends, and who set that time. Null
   *  when no rest is left. */
  readonly until: number | null
  readonly until_by: (typeof STANDING_UNTIL_BY)[number] | null
}

/** The last answer this server process saw on a runtime. */
export interface RuntimeLastSuccess {
  /** When the call that answered started; null when its caller did not say. */
  readonly started_at: number | null
  readonly at: number
}

/** Where an operator account's credential lives: a reference, never the secret. */
export type ProviderCredentialSource =
  | { readonly kind: 'env'; readonly name: string }
  | { readonly kind: 'file'; readonly path: string }
  | { readonly kind: 'official_client_home'; readonly client: string; readonly home: string }
  | { readonly kind: 'provider_row'; readonly provider: string }

/** One operator account of GET /api/v1/runtime/accounts. `scope` is numbered
 *  per response; `runtime_ids` joins the runtime document and `scope_id` joins
 *  the usage history. */
export interface ProviderUsageScope {
  readonly scope: string
  readonly scope_id: string
  readonly credential_source: ProviderCredentialSource
  readonly runtime_ids: readonly string[]
  readonly credential_state: RuntimeCredentialState
  readonly providers: readonly { readonly id: string; readonly display_name: string }[]
  readonly state: 'reported' | 'reported_no_windows' | 'not_reported_since_start'
  readonly observed_at?: number
  readonly source?: string
  readonly windows: readonly ProviderUsageWindow[]
  /** Null for an account no runtime uses now. */
  readonly standing: RuntimeStanding | null
}

export interface RuntimeQuotaRest {
  readonly cause: 'payment_refused' | 'provider_quota_refused' | 'usage_read'
  readonly reset_stated: boolean
  readonly until: number
}

export type RuntimeAttemptFailure =
  | 'server_error'
  | 'provider_capacity'
  | 'network_transient'
  | 'provider_timeout'

export interface RuntimeFailedAttempt {
  readonly noted_at: number
  readonly failure: RuntimeAttemptFailure
  readonly recorded_by: string
}

export interface RuntimeCapabilities {
  readonly supports_image_input?: boolean
  readonly supports_image_output?: boolean
  readonly vision_input?: boolean
  readonly image_output?: boolean
}

export interface RuntimeMediaOverrides {
  readonly vision_reader?: string | null
  readonly image_generator?: string | null
}

export interface RuntimeMediaCapabilities {
  readonly visionInput: boolean
  readonly imageOutput: boolean
}

/** How an exact lane calls a runtime one of its `slots` names: the server
 *  decides it from the runtime table's api format. */
export type ExactSlotKind = 'http' | 'cli'

export interface RuntimeResolution {
  readonly id: string
  /** Provider display name: prose for people, not a key. */
  readonly provider: string
  /** The `[providers.<id>]` key; operator accounts name providers by this id. */
  readonly provider_id: string
  readonly model: string
  /** The `[models.<id>]` table this runtime's model comes from, before
   *  `efforts` expand it. */
  readonly model_table_id: string
  readonly effective_max_context: number
  readonly max_context_source: string
  readonly api_max_concurrent?: number | null
  readonly max_output_tokens: number | null
  readonly is_local: boolean
  readonly is_default: boolean
  readonly credential_state?: RuntimeCredentialState
  readonly quota_rest: RuntimeQuotaRest | null
  readonly capabilities?: RuntimeCapabilities | null
  readonly supports_image_input?: boolean
  readonly supports_image_output?: boolean
  readonly vision_input?: boolean
  readonly image_output?: boolean
  // Liveness facts the server keeps apart from quota_rest. Absent means the
  // payload did not say; it is not read as healthy.
  readonly credential_refused_at?: number | null
  readonly rate_limited?: boolean
  readonly rate_limit_resets_at?: number | null
  readonly failed_attempt?: RuntimeFailedAttempt | null
  readonly standing: RuntimeStanding
  readonly last_success: RuntimeLastSuccess | null
  /** Absent when the payload did not say; a lane then shows no kind for it. */
  readonly exact_slot_kind?: ExactSlotKind
}

export type RuntimeLaneOrder = 'fixed' | 'spread_by_keeper'

export function resolveRuntimeMediaCapabilities(
  rt: Pick<
    RuntimeResolution,
    'capabilities' | 'supports_image_input' | 'supports_image_output' | 'vision_input' | 'image_output'
  > | null | undefined,
): RuntimeMediaCapabilities {
  if (!rt) return { visionInput: false, imageOutput: false }
  const visionInput =
    rt.capabilities?.supports_image_input === true
    || rt.capabilities?.vision_input === true
    || rt.supports_image_input === true
    || rt.vision_input === true
  const imageOutput =
    rt.capabilities?.supports_image_output === true
    || rt.capabilities?.image_output === true
    || rt.supports_image_output === true
    || rt.image_output === true
  return { visionInput, imageOutput }
}

export function resolveLaneMediaCapabilities(
  candidateIds: readonly string[],
  runtimeById: ReadonlyMap<string, RuntimeResolution>,
): RuntimeMediaCapabilities {
  let visionInput = false
  let imageOutput = false
  for (const id of candidateIds) {
    const caps = resolveRuntimeMediaCapabilities(runtimeById.get(id))
    if (caps.visionInput) visionInput = true
    if (caps.imageOutput) imageOutput = true
    if (visionInput && imageOutput) break
  }
  return { visionInput, imageOutput }
}

export interface RuntimeLaneSnapshot {
  readonly id: string
  readonly declared: boolean
  readonly runtime_ids: readonly string[]
  /** `spread_by_keeper` starts each Keeper at a different candidate, so
   *  `runtime_ids` is the set, not the order one Keeper walks. */
  readonly order: RuntimeLaneOrder
}

/** An Exact lane and the admitted runtime ids it walks, in the order its
 *  one `slots` list gives (RFC quotas D12). */
export interface RuntimeExactLane {
  readonly id: string
  readonly runtime_ids: readonly string[]
}

/** The Exact lanes the server's registry admits, or why it could not read
 *  them. An unread registry is not an empty one. */
export type RuntimeExactLanes =
  | { readonly state: 'read'; readonly lanes: readonly RuntimeExactLane[] }
  | { readonly state: 'unavailable'; readonly reason: string }

export interface RuntimeAssignment {
  readonly keeper: string
  readonly assignment_source: 'explicit' | 'default'
  readonly resolved:
    | { readonly kind: 'lane' | 'missing'; readonly id: string | null }
    | {
        readonly kind: 'unavailable'
        readonly id: string
        readonly reason: {
          readonly kind: string
          readonly message: string
          readonly provider_id: string
          readonly provider_label: string
          readonly model_id: string
        }
      }
}

export interface RuntimeResolvedPayload {
  readonly generated_at_iso?: string
  readonly config_path: string | null
  readonly default_route: string | null
  /** [runtime].spare: the lane an operator Keeper's walk goes on into after its own candidates. */
  readonly spare_lane: string | null
  readonly default_runtime: RuntimeResolution | null
  readonly runtimes: readonly RuntimeResolution[]
  readonly lanes: readonly RuntimeLaneSnapshot[]
  readonly exact_lanes: RuntimeExactLanes
  readonly assignments: readonly RuntimeAssignment[]
  readonly media?: RuntimeMediaOverrides | null
  readonly provider_admission?: readonly RuntimeProviderAdmission[]
}

/** GET /api/v1/runtime/accounts: the operator's provider accounts, admin only. */
export interface RuntimeAccountsPayload {
  readonly generated_at_iso: string
  readonly source: string
  readonly provider_usage_windows_since: number
  readonly provider_usage_windows: readonly ProviderUsageScope[]
}

/** The shared cache entry of the resolved runtime document, how long a read
 *  stays fresh, and the notices that mark it stale. The Quotas tab, the
 *  Pulse bundle and every select that lists runtimes read it with these. */
export const RUNTIME_RESOLVED_KEY = 'runtime:resolved'
export const RUNTIME_RESOLVED_TTL_MS = 15_000
/** The runtime document follows its own notices (RFC a-notice-names-the-read-that-changed §3.7). */
export const RUNTIME_RESOLVED_READS: readonly ServerRead[] = ['runtime_resolved']
export const RUNTIME_RESOLVED_NOTICES: readonly string[] = noticeNamesFor(RUNTIME_RESOLVED_READS)

/** `Query.runtimeResolved` decoded at the boundary. A payload the mapper
 *  rejects arrives as a decode error, not as a partly read value. The Quotas,
 *  Lanes, Pulse, and Keeper runtime picker views share the `runtime:resolved`
 *  cache entry, so every caller loads it through this one function. */
export async function loadRuntimeResolved(
  signal: AbortSignal,
): Promise<Result<RuntimeResolvedPayload, ApiError>> {
  return fetchRuntimeResolvedRelay(signal)
}

/** One page of `Query.laneRunsPage`, every run kind decoded. */
export function loadLaneRunsPage(
  query: LaneRunsQuery,
  signal: AbortSignal,
): Promise<Result<LaneRunsResponse, ApiError>> {
  return fetchLaneRunsPageGql(query, signal)
}

/** One opened run of `Query.laneRun(runId:)`, payloads included. */
export function loadLaneRun(
  runId: string,
  signal: AbortSignal,
): Promise<Result<LaneRunRecord, ApiError>> {
  return fetchLaneRunDetailGql(runId, signal)
}

/** Where a host provider row comes from: declared in this server's
 *  runtime.toml, or one it could add from the provider catalog or a MASC
 *  integration. */
export type SetupIntegrationOrigin = 'runtime_config' | 'agent_core_catalog' | 'masc_integration'

export interface SetupIntegration {
  readonly id: string
  readonly display_name: string
  readonly protocol?: string | null
  readonly origin: SetupIntegrationOrigin
  readonly setup_support: string
  readonly enabled?: boolean
  readonly credential_kind?: string | null
  readonly configured_runtime_ids?: readonly string[]
  /** The server writes an API key saved for this row into runtime.toml: a
   *  declared HTTP provider. A CLI provider signs in through its client. */
  readonly api_key_writable: boolean
}

/** One row of the setup inventory's `account_emails`: the email and plan
 *  labels the client's own login file reports for a provider's account. */
export type SetupAccountEmail =
  | { readonly integration_id: string; readonly state: 'read'; readonly email: string; readonly plan?: readonly string[] }
  | { readonly integration_id: string; readonly state: 'not_read'; readonly cause: string }

export interface SetupInventoryPayload {
  readonly default_runtime_id?: string | null
  readonly integrations: readonly SetupIntegration[]
  readonly account_emails?: readonly SetupAccountEmail[]
}

export interface MultiAccountProviderAccount {
  readonly provider_account_id?: string
  readonly id?: string
  readonly account_ref?: string
  readonly integration_id?: string
  readonly provider?: string
  readonly kind?: 'login' | 'key' | string
  readonly key?: string
  readonly removal?: string
  readonly replacement?: string
}

export interface MultiAccountProviderAccountsResponse {
  readonly provider_accounts?: readonly MultiAccountProviderAccount[]
  readonly accounts?: readonly MultiAccountProviderAccount[]
  readonly runtimes?: readonly {
    readonly runtime_id: string
    readonly provider_account_id: string
    readonly integration_id?: string
  }[]
}

export interface MultiAccountIntegration {
  readonly integration_id: string
  readonly display_name: string
  readonly connect: readonly string[]
  readonly models: readonly string[]
  readonly calls?: string
  /** With `calls: "refused"`: the code of the refusal. */
  readonly refusal?: string
}

export interface MultiAccountIntegrationsResponse {
  readonly integrations?: readonly MultiAccountIntegration[]
}

export interface LaneAddonAskRow {
  readonly declaration_id: string
  readonly title: string
  readonly ask_id: string
  readonly context: string | null
  readonly questions: readonly AskQuestionItem[]
}

export interface LaneAddonAsksResponse {
  readonly asks: readonly LaneAddonAskRow[]
}

export interface CacheStatsPayload {
  readonly entries: number
  readonly fresh: number
  readonly stale: number
  readonly expired: number
  readonly ready_fresh: number
  readonly ready_stale: number
  readonly computing: number
  readonly max_entries: number
  readonly hits_total: number
  readonly misses_total: number
  readonly hit_ratio: number
  readonly timeout_circuit_open: number
  readonly timeout_circuit_tracked: number
  readonly entries_truncated_to: number
  readonly entry_details: readonly (
    | {
        readonly key: string
        readonly kind: 'fresh' | 'stale' | 'expired'
        readonly ttl_remaining_ms: number
        readonly stale_remaining_ms: number
      }
    | {
        readonly key: string
        readonly kind: 'computing'
        readonly computing_for_ms: number
        readonly has_stale_fallback: boolean
      }
  )[]
}

export type ModelMetricsCachedInput = CachedInputMetric

export interface ModelMetricsBucket {
  readonly ts_start: number
  readonly entry_count: number
  readonly success_count: number
  readonly error_count: number
  readonly p50_latency_ms: number | null
  readonly p95_latency_ms: number | null
  readonly error_rate: number
  readonly total_cost_usd: number | null
  readonly cache_hit_ratio: number | null
  readonly cached_input: ModelMetricsCachedInput | null
  readonly input_tokens?: number | null
  readonly output_tokens?: number | null
}

export interface ModelMetricsRow {
  readonly model_id: string
  readonly entry_count: number
  readonly avg_tok_per_sec: number | null
  readonly p50_latency_ms: number | null
  readonly p95_latency_ms: number | null
  readonly total_input_tokens: number | null
  readonly total_output_tokens: number | null
  readonly total_cache_read_tokens: number | null
  readonly cached_input: ModelMetricsCachedInput | null
  readonly total_cache_creation_tokens: number | null
  readonly success_count: number
  readonly error_count: number
  readonly total_cost_usd: number | null
  readonly total_tool_calls: number
  readonly buckets: readonly ModelMetricsBucket[]
}

export interface ModelsMetricsPayload {
  readonly window_minutes: number
  readonly bucket_minutes: number
  readonly total_entries: number
  readonly total_error_entries: number
  readonly cost_ledger_read?:
    | { readonly state: 'available'; readonly malformed_rows: number }
    | { readonly state: 'unavailable'; readonly detail: string }
  readonly models: readonly ModelMetricsRow[]
}

export interface KeeperCostRow {
  readonly keeper_name: string
  readonly total_cost_usd: number | null
  readonly cost_reported_samples: number
  readonly cost_unreported_samples: number
  readonly total_input_tokens: number | null
  readonly total_output_tokens: number | null
  readonly total_tokens: number | null
  readonly tokens_reported_samples: number
  readonly p50_latency_ms: number | null
  readonly p95_latency_ms: number | null
  readonly sample_count: number
}

export interface KeeperCostsPayload {
  readonly window_minutes?: number
  readonly keepers: readonly KeeperCostRow[]
  readonly generated_at?: number | null
}

/** The `source` of the window that reports an account's share of the OpenCode
 *  Go plan. */
export const OPENCODE_GO_USAGE_SOURCE = 'opencode_go.usage'

/** What gateways said the requests of one Keeper spent, per billing label the
 *  gateway sent (`Query.keeperGatewaySpend`). `requests_with_allowance` are the
 *  requests among `requests` that carried an allowance. */
export interface KeeperGatewaySpendRow {
  readonly keeper_name: string
  readonly billing_source: string | null
  readonly requests: number
  readonly requests_with_allowance: number
  readonly allowance_usd: number
}

export interface KeeperGatewaySpendPayload {
  readonly first_day: string
  readonly last_day: string
  readonly days_with_rows: number
  readonly rows: readonly KeeperGatewaySpendRow[]
}

export interface KeeperEfficiencyRow {
  readonly keeper: string
  readonly turns: number
  readonly input_tokens: number
  readonly output_tokens: number
  readonly cache_read_tokens?: number | null
  readonly cache_paired_read_tokens?: number | null
  readonly cache_paired_input_tokens?: number | null
  readonly cache_hit_pct?: number | null
  readonly cost_usd: number
  readonly cost_complete?: boolean
  readonly calls: number
  readonly failed: number
  readonly deferred: number
  readonly tool_ms: number
}

export interface KeeperEfficiencyPayload {
  readonly month: string
  readonly generated_at: number
  readonly days_covered: number
  readonly keepers: readonly KeeperEfficiencyRow[]
  readonly fleet: {
    readonly turns_total: number
    readonly calls_per_turn: number
    readonly tool_s_per_turn: number
    readonly output_tokens_per_turn: number
    readonly input_tokens_per_turn: number
    readonly cost_usd_per_turn: number
    readonly cost_complete?: boolean
  }
}

export interface RuntimeProbeProviderRow {
  readonly runtime_id: string
  readonly provider_id: string
  readonly provider_display_name: string
  readonly model_id: string
  readonly protocol: string
  readonly runtime_kind: 'cli' | 'local' | 'http'
  readonly transport: 'cli' | 'http'
  readonly status: string
  readonly reachable: boolean | null
  readonly http_status: number | null
  readonly latency_ms: number | null
  readonly error: string | null
  readonly checked_at: string
}

export interface RuntimeProbePayload {
  readonly generated_at: string
  readonly cache_ttl_sec: number
  readonly cache_age_sec: number | null
  readonly cache_hit: boolean
  readonly refresh_state: 'fresh' | 'recent' | 'served_stale' | 'warming_up'
  readonly probe: {
    readonly status: string
    readonly probe_ok: boolean
    readonly checked_at: string
    readonly summary: {
      readonly runtimes: number
      readonly probed: number
      readonly reachable: number
      readonly failed: number
      readonly skipped: number
      readonly default_runtime_id: string | null
    }
    readonly providers: readonly RuntimeProbeProviderRow[]
    readonly errors: readonly string[]
    readonly observations: readonly string[]
    readonly limitations: readonly string[]
  }
}

export interface ToolMetricStat {
  readonly call_count: number
  readonly failure_count: number
  readonly failure_classes: {
    readonly dependency_unavailable: number
    readonly policy_rejection: number
    readonly runtime_failure: number
    readonly workflow_rejection: number
    readonly operator_cancelled: number
  }
  readonly failure_unclassified_count: number
  readonly deferred_count: number
  readonly total_ms: number
  readonly p50_ms: number | null
  readonly p95_ms: number | null
  readonly max_ms: number | null
}

export interface ToolMetricsSeriesPayload {
  readonly generated_at: number
  readonly window: {
    readonly since: number
    readonly until: number
    readonly bucket: 'hour' | 'day'
    readonly bucket_seconds: number
  }
  readonly tool: string | null
  readonly total: ToolMetricStat
  readonly buckets: readonly ({ readonly start: number } & ToolMetricStat)[]
  readonly top_by_time?: readonly ({ readonly name: string } & ToolMetricStat)[]
}

export interface DashboardToolRow {
  readonly name: string
  readonly description?: string | null
  readonly calls?: number | null
  readonly failure_count?: number
  readonly deferred_count?: number
  readonly failure_rate?: number | null
  readonly p95_ms?: number | null
  readonly domain?: string
  readonly family?: string
}

export interface LaneAddonReadingSpec {
  readonly lane_id: string
  readonly path: readonly string[]
  readonly label: string
  readonly unit: string | null
  readonly format: 'text' | 'number' | 'boolean' | 'json'
}

export interface LaneAddonInstanceRow {
  readonly package?: {
    readonly id?: string
    readonly action_tool?: string | null
    readonly presentation?: {
      readonly description: string | null
      readonly readings: readonly LaneAddonReadingSpec[]
    }
    /** Wire values the rack model parses (`addon-rack.ts`); nothing reads them before that. */
    readonly outputs?: unknown
    readonly exported_tools?: unknown
    readonly contributions?: unknown
    readonly exact_outputs?: unknown
    readonly refresh_policy?: unknown
    readonly model_access?: unknown
    readonly web_search?: unknown
    readonly shared_storage?: unknown
    readonly service?: unknown
    /** Absent when the package declares no category. */
    readonly ui_category?: unknown
  }
  /** The binding the worker was attached with; parsed by the rack model. */
  readonly binding?: unknown
  /** Who may read this worker's rows; parsed by the rack model. */
  readonly visibility?: unknown
  /** The declaration the worker was started from (`id`, `source_path`, `revision`); null for a manual attach. */
  readonly configuration?: unknown
  readonly instance_id: string
  readonly addon_id: string
  readonly title: string
  readonly revision: string
  readonly incarnation: string
  readonly run_id: string
  readonly runtime_presence?: 'live' | 'retained'
  /** A live worker's pending restart; parsed by `addon-restart.ts`. */
  readonly restart_request?: unknown
  /** A live worker the server is retiring; its phase can still read `failed`. */
  readonly stopping?: boolean
  readonly phase: { readonly kind: string; readonly message?: string }
  readonly observation_seq: number
  readonly rows_count: number
  readonly observation_pending?: boolean
  readonly action_schema: Record<string, unknown> | null
  readonly host_requests?: {
    readonly cycles?: number
    readonly waiting?: readonly { readonly request_id: string; readonly reason: Record<string, unknown> }[]
    readonly issue?: Record<string, unknown> | null
  }
}

/** A worker that runs now and takes calls: live, attached or observing, not being retired, and known by its
 *  instance and incarnation. */
export function isServingWorker(instance: LaneAddonInstanceRow): boolean {
  return instance.runtime_presence === 'live' && instance.stopping === false
    && (instance.phase.kind === 'attached' || instance.phase.kind === 'observing')
    && !!instance.incarnation && !!instance.instance_id
}

/** `Lane_addon_application.to_json`: what the last configuration pass did with one declaration. */
export type LaneAddonApplication =
  | { readonly kind: 'starting' }
  | { readonly kind: 'cleaning' }
  | { readonly kind: 'applied'; readonly instance_id: string }
  | { readonly kind: 'inactive' }
  | { readonly kind: 'failed'; readonly messages: readonly string[] }
  | { readonly kind: 'unknown'; readonly messages: readonly string[] }

/** A declaration file the configuration pass refused. `id` is null when the file named none it could read. */
export interface LaneAddonConfigurationIssue {
  readonly source_path: string
  readonly id: string | null
  readonly message: string
}

export interface LaneAddonDeclaration {
  readonly id: string
  readonly source_path: string
  readonly enabled: boolean
  readonly instance_id: string | null
  /** Revision of the file's text as the server last read it; null when the server sends none. */
  readonly source_revision: string | null
  /** Revision of the worker inputs this declaration asks for (id, run, package, binding); null when the server sends none. */
  readonly desired_revision: string | null
  readonly application: LaneAddonApplication
  readonly title: string | null
  /** The package's `ui_category`, which the Add-on menu groups by; null when the package declares none and the server omits it. */
  readonly ui_category: string | null
  /** Declared run bundle (`#57822`); omitted by legacy fixtures. */
  readonly run_id?: string
  /** Declared package summary (`#57822`); omitted by legacy fixtures. */
  readonly package?: LaneAddonInstanceRow['package']
  /** Resolved read visibility (`#57822`), or `null` when upstream producer is unresolved / outside read access. */
  readonly visibility?: unknown
  /** Full binding for admins, sanitized connection-only `{ sources, records? }` projection for non-admins, or `null` when unparsable (`#57822`). */
  readonly binding?: unknown
  /** Output ports exclusively populated by host-authenticated inbound webhooks. */
  readonly webhook_outputs?: readonly string[]
  /** Action ports owned by host-authenticated outbound webhooks. */
  readonly webhook_actions?: readonly string[]
}

export interface LaneAddonConfiguration {
  readonly directory: string
  readonly complete: boolean
  readonly issues: readonly LaneAddonConfigurationIssue[]
  readonly declarations: readonly LaneAddonDeclaration[]
}

export interface LaneAddonsPayload {
  readonly configuration: LaneAddonConfiguration | null
  readonly instances: readonly LaneAddonInstanceRow[]
  readonly rows: readonly Record<string, unknown>[]
  readonly coverage: readonly Record<string, unknown>[]
}

/**
 * Resource cache key of the Add-ons tab's `GET /api/v1/lane-addons` read. The
 * shell's Lane Add-on menu reads the same entry instead of sending its own.
 */
export const LANE_ADDONS_CACHE_KEY = 'runtime:lane-addons'

/** The read behind {@link LANE_ADDONS_CACHE_KEY}, and the cache options every
 *  reader of that entry passes, so the entry keeps one TTL and topic set. */
export const LANE_ADDONS_PATH = '/api/v1/lane-addons'
export const LANE_ADDONS_CACHE_OPTIONS = {
  ttlMs: 15_000,
  topics: ['lane_addon', 'lane_addon_exports_changed'],
} as const

/**
 * Resource cache key of the saved subscriptions the Keepers workspace marks its Keepers from
 * (`Query.keeperAddonSubscriptions`). It is named here so the Add-ons tab can mark that read stale after
 * it saves subscriptions: the server announces nothing when they change.
 */
export const KEEPER_ADDON_SUBSCRIPTIONS_KEY = 'keepers:addon-subscriptions'

export interface BrowserClientRow {
  readonly clientId: string
  readonly browser: string
  readonly version: string
  readonly engineVersion?: string
  readonly transport: string
  readonly space?: { readonly id: number; readonly name: string } | null
  readonly interactions?: readonly {
    readonly requestId: string
    readonly actor: string | null
    readonly action: string
    readonly tabId: number | null
    readonly phase: string
  }[]
}

export interface BrowserClientsPayload {
  readonly clients: readonly BrowserClientRow[]
  readonly inventoryComplete: boolean
  readonly inventoryIssues: readonly {
    readonly kind: string
    readonly instanceId?: string
    readonly instances?: readonly string[]
    readonly message?: string
    readonly space?: string
  }[]
  readonly automatic?: { readonly browse: { readonly ok: boolean; readonly data?: unknown; readonly error?: unknown } }
}

export interface BrowserTabRow {
  readonly id: number
  readonly title: string
  readonly url: string
  readonly active: boolean
  readonly windowId?: number | null
  readonly openedBy?: string | null
}

// ── Quota Billing Honesty Classifier & Currency Formatters ──

export function canonicalizeCurrency(currency: string): string {
  const raw = currency.trim()
  const norm = raw.toUpperCase()
  if (norm === '' || norm === 'USD' || norm === '$') return 'USD'
  if (norm === 'CNY' || norm === 'RMB') return 'CNY'
  if (norm === 'CREDITS' || norm === 'CREDIT') return 'CREDITS'
  return raw
}

export function formatCreditAmount(amount: number, currency: string): string {
  if (!Number.isFinite(amount)) return '없음'
  const canonical = canonicalizeCurrency(currency)
  const isSmallPositive = amount > 0 && amount < 0.01
  const formatted = amount.toLocaleString('en-US', {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  })
  if (canonical === 'USD') {
    return isSmallPositive ? '$<0.01' : `$${formatted}`
  }
  if (canonical === 'CNY') {
    return isSmallPositive ? 'CNY <0.01' : `CNY ${formatted}`
  }
  if (canonical === 'CREDITS') {
    return isSmallPositive ? '<0.01 credits' : `${formatted} credits`
  }
  return isSmallPositive ? `<0.01 ${canonical}` : `${formatted} ${canonical}`
}

export function formatCreditBalance(
  remaining: number,
  total: number | null,
  currency: string,
): string {
  const rem = formatCreditAmount(remaining, currency)
  if (total !== null && Number.isFinite(total) && total > 0) {
    return `${rem} / ${formatCreditAmount(total, currency)}`
  }
  return rem
}

export function isWindowResetElapsed(
  w: ProviderUsageWindow,
  nowSec: number = Date.now() / 1000,
): boolean {
  return w.resets_at !== null && w.resets_at <= nowSec && w.observed_at < w.resets_at
}

/** A spent reading made at or after its stated reset has no known end.
 * Preserve older observations so callers can distinguish an elapsed window. */
export function windowResetForDisplay(w: ProviderUsageWindow, nowSec: number): number | null {
  const t = w.resets_at
  if (t === null || !Number.isFinite(t) || t <= 0) return null
  return t <= nowSec && isWindowCurrentlySpent(w, nowSec) ? null : t
}

/** What a window says once its reset has passed with no report since: the
 *  value it holds was read before the reset and says nothing of the new
 *  window (RFC quotas D5-3). Any unit: a spend or a balance read before the
 *  reset is as old as a percent. */
export const RESET_WITHOUT_OBSERVATION = '리셋 뒤 관측 없음'

export type QuotaCostClassification =
  | { readonly kind: 'subscription_zero'; readonly badge: '$0 Sub' }
  | { readonly kind: 'overage'; readonly inUse: boolean; readonly badge: string }
  | { readonly kind: 'exhausted_zero'; readonly badge: '$0 Exhausted' }
  | {
      readonly kind: 'amount'
      readonly amount: number
      readonly total: number | null
      readonly currency: string
      readonly badge: string
    }
  | {
      readonly kind: 'spend'
      readonly amount: number
      readonly currency: 'USD'
      readonly badge: string
    }
  | { readonly kind: 'unreported'; readonly badge: '? Unreported' }

function isDisplayOnlyBoosterCredit(w: ProviderUsageWindow): boolean {
  return (
    w.role === 'counts_other_use'
    && w.window.kind === 'provider_label'
    && w.window.label.trim().toLowerCase() === 'booster credit balance'
  )
}

/** Return the windows that can describe current headroom or the earliest
 * group recovery. The server's standing decides whether calls are deferred.
 * The full window list stays visible in the account details. */
export function modelGroupLimits(windows: readonly ProviderUsageWindow[], nowSec: number) {
  const plan = windows.filter(w => w.source === 'antigravity.usage' && w.role === 'gates_model_calls')
  if (plan.length === 0) return null
  const grouped = plan.find(w => w.model_group != null)
  // In a legacy report every window is a separate alternative, just as
  // in the server's per_window rule. Never infer membership from labels.
  const count = grouped?.model_group?.count ?? plan.length
  const covered = new Set<number>()
  const blocking = new Map<number, ProviderUsageWindow>()
  const relevant = new Set(windows.filter(w => w.source !== 'antigravity.usage'))
  for (const [position, w] of plan.entries()) {
    const group = w.model_group
    if (grouped && (!group || group.count !== count || w.observed_at !== grouped.observed_at)) {
      return { exhausted: false, complete: false, relevant }
    }
    const index = group?.index ?? position
    covered.add(index)
    if (!isWindowCurrentlySpent(w, nowSec)) continue
    // One group waits for its last spent limit. A missing reset, or one
    // already past when the spent value was read, has no trusted end.
    const prior = blocking.get(index)
    if (!prior || w.resets_at === null || w.resets_at <= nowSec
      || (prior.resets_at !== null && prior.resets_at > nowSec && w.resets_at > prior.resets_at)) {
      blocking.set(index, w)
    }
  }
  if (covered.size !== count) return { exhausted: false, complete: false, relevant }
  const exhausted = blocking.size === count
  if (exhausted) {
    const limits = Array.from(blocking.values())
    const undated = limits.find(w => w.resets_at === null || w.resets_at <= nowSec)
    // Once any group reopens, a later weekly reset elsewhere cannot
    // determine this account's recovery time.
    relevant.add(undated ?? limits.reduce((a, b) =>
      a.resets_at !== null && b.resets_at !== null && b.resets_at < a.resets_at ? b : a))
  } else {
    for (const [position, w] of plan.entries()) {
      if (!blocking.has(w.model_group?.index ?? position)) relevant.add(w)
    }
  }
  return { exhausted, complete: true, relevant }
}

export function classifyQuotaScope(
  scope: ProviderUsageScope,
  nowSec: number = Date.now() / 1000,
): QuotaCostClassification {
  if (scope.state !== 'reported' || scope.windows.length === 0) {
    return { kind: 'unreported', badge: '? Unreported' }
  }

  let hasSub = false
  let hasCreditUnlimited = false
  let hasOverage = false
  let overageInUse = false
  let hasResetCreditAllowance = false
  const positiveCredits: {
    remaining: number
    total: number | null
    currency: string
    displayOnlyBooster: boolean
  }[] = []
  let spentGatingCreditBalanceCount = 0
  let hasSpentAnyCreditBalance = false
  let hasSpentGatingUsdCap = false
  let bestUsdUsage: { value: number; limit: number | null } | null = null
  let hasSpentGatingPlanWindow = false
  const groups = modelGroupLimits(scope.windows, nowSec)

  for (const w of scope.windows) {
    const u = w.utilization
    const currentlySpent = isWindowCurrentlySpent(w, nowSec)
    // Read before its reset passed: the amount, balance or overage it holds is
    // of the old window (RFC quotas D5-3).
    const resetElapsed = isWindowResetElapsed(w, nowSec)
    const gatesCalls = w.role === 'gates_model_calls'
    switch (u.unit) {
      case 'fraction':
      case 'percent':
        if (gatesCalls) {
          hasSub = true
          if (w.source !== 'antigravity.usage' && currentlySpent) {
            hasSpentGatingPlanWindow = true
          }
        }
        break
      case 'credit_unlimited':
        hasSub = true
        hasCreditUnlimited = true
        break
      case 'credit_overage':
        hasSub = true
        hasOverage = true
        if (u.in_use && !resetElapsed) overageInUse = true
        break
      case 'credit_balance':
        if (resetElapsed) {
          hasResetCreditAllowance = true
        } else if (!currentlySpent && u.remaining > 0) {
          positiveCredits.push({
            remaining: u.remaining,
            total: u.total,
            currency: canonicalizeCurrency(u.currency || 'USD'),
            displayOnlyBooster: isDisplayOnlyBoosterCredit(w),
          })
        } else if (currentlySpent) {
          hasSpentAnyCreditBalance = true
          if (gatesCalls) spentGatingCreditBalanceCount += 1
        }
        break
      case 'usd':
        if (currentlySpent && gatesCalls) {
          hasSpentGatingUsdCap = true
        } else if (!currentlySpent && !resetElapsed) {
          bestUsdUsage = { value: u.value, limit: u.limit }
        }
        break
      case 'credit_retracted':
        break
    }
  }

  // An explicit key-level USD spend cap hit (e.g. OpenRouter /key limit_remaining = 0)
  // blocks this key even if an org-level balance observation still shows positive credits.
  if (hasSpentGatingUsdCap) {
    return { kind: 'exhausted_zero', badge: '$0 Exhausted' }
  }

  const planExhausted = hasSpentGatingPlanWindow || groups?.exhausted === true

  const bypassingCredits = positiveCredits.filter((c) => !c.displayOnlyBooster)
  const effectiveCredits = planExhausted ? bypassingCredits : positiveCredits

  // Positive remaining credits keep hybrid accounts (Codex, Ollama Cloud) and
  // multi-currency balances (DeepSeek CNY + USD) usable. Display-only Kimi booster
  // balances do not bypass a spent Kimi gating plan window.
  if (effectiveCredits.length > 0) {
    const byCurrency = new Map<string, { remaining: number; total: number | null; count: number }>()
    for (const c of effectiveCredits) {
      const existing = byCurrency.get(c.currency)
      if (existing) {
        existing.remaining += c.remaining
        existing.total = existing.total !== null && c.total !== null ? existing.total + c.total : null
        existing.count += 1
      } else {
        byCurrency.set(c.currency, { remaining: c.remaining, total: c.total, count: 1 })
      }
    }
    const preferredCurrency = byCurrency.has('USD')
      ? 'USD'
      : effectiveCredits[0]!.currency
    const preferred = byCurrency.get(preferredCurrency)!
    if (
      preferredCurrency === 'USD'
      && bestUsdUsage !== null
      && bestUsdUsage.limit !== null
      && bestUsdUsage.limit > 0
    ) {
      const keyRemaining = Math.max(0, bestUsdUsage.limit - bestUsdUsage.value)
      if (keyRemaining < preferred.remaining) {
        return {
          kind: 'amount',
          amount: keyRemaining,
          total: bestUsdUsage.limit,
          currency: 'USD',
          badge: `${formatCreditAmount(keyRemaining, 'USD')} 남음`,
        }
      }
    }
    return {
      kind: 'amount',
      amount: preferred.remaining,
      total: preferred.total,
      currency: preferredCurrency,
      badge: formatCreditAmount(preferred.remaining, preferredCurrency),
    }
  }

  if (hasCreditUnlimited) {
    return { kind: 'subscription_zero', badge: '$0 Sub' }
  }

  if (hasOverage && (overageInUse || planExhausted)) {
    return {
      kind: 'overage',
      inUse: overageInUse,
      badge: overageInUse ? '추가 크레딧 사용 중' : '추가 크레딧 활성',
    }
  }

  if (
    planExhausted
    || spentGatingCreditBalanceCount > 0
    || (hasSpentAnyCreditBalance && !hasSub && !hasResetCreditAllowance)
  ) {
    return { kind: 'exhausted_zero', badge: '$0 Exhausted' }
  }

  if (bestUsdUsage !== null) {
    if (bestUsdUsage.limit !== null && bestUsdUsage.limit > 0) {
      const remaining = Math.max(0, bestUsdUsage.limit - bestUsdUsage.value)
      return {
        kind: 'amount',
        amount: remaining,
        total: bestUsdUsage.limit,
        currency: 'USD',
        badge: `${formatCreditAmount(remaining, 'USD')} 남음`,
      }
    }
    return {
      kind: 'spend',
      amount: bestUsdUsage.value,
      currency: 'USD',
      badge: `${formatCreditAmount(bestUsdUsage.value, 'USD')} 누적 사용`,
    }
  }

  if (hasSub || hasResetCreditAllowance) return { kind: 'subscription_zero', badge: '$0 Sub' }
  return { kind: 'unreported', badge: '? Unreported' }
}

export function maxUtilizationPct(
  scope: ProviderUsageScope,
  nowSec: number = Date.now() / 1000,
): number | null {
  let maxPct: number | null = null
  for (const w of scope.windows) {
    if (w.role !== 'gates_model_calls') continue
    // A stale reading (taken before its reset time, which has since passed)
    // says nothing about now and is skipped; a reading seen spent at or after
    // its own reset still speaks (see isWindowCurrentlySpent / gating_reading).
    if (isWindowResetElapsed(w, nowSec)) continue
    const u = w.utilization
    let pct: number | null = null
    if (u.unit === 'fraction') pct = Math.min(100, Math.max(0, u.value * 100))
    else if (u.unit === 'percent') pct = Math.min(100, Math.max(0, u.value))
    else if (u.unit === 'usd' && u.limit && u.limit > 0) pct = Math.min(100, Math.max(0, (u.value / u.limit) * 100))
    else if (u.unit === 'credit_balance' && u.total && u.total > 0) {
      pct = Math.min(100, Math.max(0, ((u.total - u.remaining) / u.total) * 100))
    }
    if (pct !== null && (maxPct === null || pct > maxPct)) maxPct = pct
  }
  return maxPct
}

/** Provider ids with at least one runtime the server's standing holds back
 *  (blocked or deferred). Compared with `scope.providers[].id`, so it is keyed
 *  by `provider_id`, never by the display name in `provider`. */
export function restingProviderIds(runtimes: readonly RuntimeResolution[]): ReadonlySet<string> {
  return new Set(runtimes.filter((rt) => holdsCallsBack(rt.standing)).map((rt) => rt.provider_id))
}

// ── Shared Formatting & Honest Observation Helpers ──

export function toObservedNumber(val: number | null | undefined, unreportedIfNull = false): Observed<number> {
  if (typeof val === 'number' && Number.isFinite(val)) return observedValue(val)
  return unreportedIfNull ? observedUnreported() : observedAbsent()
}

export function formatCompactNumber(val: number): string {
  if (!Number.isFinite(val)) return '없음'
  const abs = Math.abs(val)
  if (abs >= 1_000_000_000) return `${(val / 1_000_000_000).toFixed(2)}B`
  if (abs >= 1_000_000) return `${(val / 1_000_000).toFixed(2)}M`
  if (abs >= 1_000) return `${(val / 1_000).toFixed(1)}k`
  return Number.isInteger(val) ? String(val) : val.toFixed(1)
}

export function formatUsd(val: number): string {
  if (!Number.isFinite(val)) return '없음'
  if (val === 0) return '$0.00'
  if (Math.abs(val) < 0.01) {
    const precise = val.toPrecision(4)
    return `$${precise.includes('e') ? precise : precise.replace(/\.?0+$/, '')}`
  }
  return `$${val.toFixed(2)}`
}

export function formatPercent(val: number): string {
  if (!Number.isFinite(val)) return '없음'
  return `${val.toFixed(1)}%`
}

export function formatMs(val: number): string {
  if (!Number.isFinite(val)) return '없음'
  if (val >= 1000) return `${(val / 1000).toFixed(2)}s`
  return `${Math.round(val)}ms`
}

export function formatUnixTime(unixSec: number | null | undefined): string {
  if (typeof unixSec !== 'number' || !Number.isFinite(unixSec) || unixSec <= 0) return '없음'
  const d = new Date(unixSec * 1000)
  return d.toISOString().replace('T', ' ').slice(5, 19)
}

export function formatIsoTime(iso: string | null | undefined): string {
  if (typeof iso !== 'string' || !iso.trim()) return '미보고'
  const ms = Date.parse(iso)
  if (!Number.isFinite(ms)) return '미보고'
  return new Date(ms).toISOString().replace('T', ' ').slice(5, 19)
}

export function formatResetCountdown(resetsAtUnix: number | null | undefined, nowUnix = Date.now() / 1000): string {
  if (typeof resetsAtUnix !== 'number' || !Number.isFinite(resetsAtUnix) || resetsAtUnix <= 0) return '없음'
  const diff = Math.max(0, Math.round(resetsAtUnix - nowUnix))
  // The one line that shows this starts with "리셋": the word is not said twice.
  if (diff === 0) return '지남'
  const hours = Math.floor(diff / 3600)
  const mins = Math.floor((diff % 3600) / 60)
  if (hours >= 24) return `${Math.floor(hours / 24)}d ${hours % 24}h`
  if (hours > 0) return `${hours}h ${mins}m`
  return `${mins}m`
}

export function windowKindLabel(kind: ProviderUsageWindowKind): string {
  switch (kind.kind) {
    case 'five_hour': return '5h'
    case 'seven_day': return '7d'
    case 'duration_minutes': return `${kind.minutes}m`
    case 'provider_label': return kind.label
  }
}

export function snapshotUnavailableReason(obs: Observed<unknown>): string | null {
  if (obs.kind === 'failed') return obs.error.message
  if (obs.kind === 'absent' || obs.kind === 'unreported') return obs.reason ?? '응답을 확인할 수 없습니다.'
  return null
}

export function localUtcOffsetMin(): number {
  const raw = -new Date().getTimezoneOffset()
  if (!Number.isFinite(raw)) return 0
  const clamped = Math.max(-840, Math.min(840, Math.trunc(raw)))
  return clamped === 0 ? 0 : clamped
}

// ── Strict Wire Decoders (distinguish omitted optional fields from malformed non-arrays) ──

export function decodeModelsMetricsPayload(raw: unknown): ModelsMetricsPayload {
  const ctx = 'GET /api/v1/models/metrics'
  const rec = expectWireRecord(raw, ctx)
  const rawModels = expectOptionalArrayField<unknown>(rec, 'models', ctx)
  const models = rawModels.map((m, idx) => {
    const mRec = expectWireRecord(m, `${ctx} models[${idx}]`)
    const modelCtx = `${ctx} models[${idx}]`
    const buckets = expectOptionalRecordArrayField<Record<string, unknown>>(mRec, 'buckets', modelCtx)
      .map(bucket => ({
        ...(bucket as unknown as ModelMetricsBucket),
        cached_input: decodeCachedInput(bucket.cached_input),
      }))
    return {
      ...(mRec as unknown as ModelMetricsRow),
      cached_input: decodeCachedInput(mRec.cached_input),
      buckets,
    }
  })
  return { ...(rec as unknown as ModelsMetricsPayload), models }
}

export function decodeToolMetricsSeriesPayload(raw: unknown): ToolMetricsSeriesPayload {
  const ctx = 'GET /api/v1/tool-metrics/series'
  const rec = expectWireRecord(raw, ctx)
  const buckets = expectOptionalRecordArrayField<ToolMetricsSeriesPayload['buckets'][number]>(rec, 'buckets', ctx)
  const top_by_time = expectOptionalRecordArrayField<NonNullable<ToolMetricsSeriesPayload['top_by_time']>[number]>(
    rec,
    'top_by_time',
    ctx,
  )
  return { ...(rec as unknown as ToolMetricsSeriesPayload), buckets, top_by_time }
}

export function decodeKeeperCostsPayload(raw: unknown): KeeperCostsPayload {
  const ctx = 'GET /api/v1/dashboard/keeper-costs'
  const rec = expectWireRecord(raw, ctx)
  const keepers = expectOptionalRecordArrayField<KeeperCostRow>(rec, 'keepers', ctx)
  return { ...(rec as unknown as KeeperCostsPayload), keepers }
}

export function decodeKeeperEfficiencyPayload(raw: unknown): KeeperEfficiencyPayload {
  const ctx = 'GET /api/v1/keeper-efficiency'
  const rec = expectWireRecord(raw, ctx)
  const keepers = expectOptionalRecordArrayField<KeeperEfficiencyRow>(rec, 'keepers', ctx)
  return { ...(rec as unknown as KeeperEfficiencyPayload), keepers }
}

// The server writes one of four refresh states
// (Runtime_probe_view.refresh_state_to_string); any other word refuses
// the read instead of showing as one of them.
function decodeProbeRefreshState(rec: Record<string, unknown>, ctx: string): RuntimeProbePayload['refresh_state'] {
  const state = expectRequiredStringField(rec, 'refresh_state', ctx)
  switch (state) {
    case 'fresh':
    case 'recent':
    case 'served_stale':
    case 'warming_up':
      return state
    default:
      throw new Error(`${ctx}: "refresh_state" 는 fresh, recent, served_stale, warming_up 중 하나입니다 (${state} 수신).`)
  }
}

export function decodeRuntimeProbePayload(raw: unknown): RuntimeProbePayload {
  const ctx = 'GET /api/v1/dashboard/runtime-probe'
  const rec = expectWireRecord(raw, ctx)
  const refresh_state = decodeProbeRefreshState(rec, ctx)
  if (rec.probe === undefined) {
    return {
      ...(rec as unknown as RuntimeProbePayload),
      refresh_state,
      probe: {
        status: 'unavailable',
        probe_ok: false,
        checked_at: '',
        summary: { runtimes: 0, probed: 0, reachable: 0, failed: 0, skipped: 0, default_runtime_id: null },
        providers: [],
        errors: [],
        observations: [],
        limitations: [],
      },
    }
  }
  const probeRec = expectWireRecord(rec.probe, `${ctx} probe`)
  const providers = expectOptionalRecordArrayField<RuntimeProbeProviderRow>(probeRec, 'providers', `${ctx} probe`)
  const errors = expectOptionalStringArrayField(probeRec, 'errors', `${ctx} probe`)
  const observations = expectOptionalStringArrayField(probeRec, 'observations', `${ctx} probe`)
  const limitations = expectOptionalStringArrayField(probeRec, 'limitations', `${ctx} probe`)
  return {
    ...(rec as unknown as RuntimeProbePayload),
    refresh_state,
    probe: {
      ...(probeRec as unknown as RuntimeProbePayload['probe']),
      providers,
      errors,
      observations,
      limitations,
    },
  }
}

// A row names an email only when the server read one, so a read row without
// a non-blank email, or a state the server does not send, refuses the read.
function decodeSetupAccountEmail(row: Record<string, unknown>, ctx: string): SetupAccountEmail {
  const integration_id = expectRequiredStringField(row, 'integration_id', ctx)
  const state = expectRequiredStringField(row, 'state', ctx)
  switch (state) {
    case 'read': {
      const email = expectRequiredStringField(row, 'email', ctx)
      if (email.trim() === '') throw new Error(`${ctx}: account_emails "email" 이 비었습니다 (${integration_id}).`)
      return { integration_id, state, email, plan: expectOptionalStringArrayField(row, 'plan', ctx) }
    }
    case 'not_read':
      return { integration_id, state, cause: expectRequiredStringField(row, 'cause', ctx) }
    default:
      throw new Error(`${ctx}: account_emails "state" 는 read 또는 not_read 입니다 (${state} 수신).`)
  }
}

export function decodeSetupInventoryPayload(raw: unknown): SetupInventoryPayload {
  const ctx = 'GET /api/v1/setup/inventory'
  const rec = expectWireRecord(raw, ctx)
  const integrations = expectOptionalRecordArrayField<SetupIntegration>(rec, 'integrations', ctx)
  const account_emails = expectOptionalRecordArrayField<Record<string, unknown>>(rec, 'account_emails', ctx)
    .map((row) => decodeSetupAccountEmail(row, ctx))
  return { ...(rec as unknown as SetupInventoryPayload), integrations, account_emails }
}

export function decodeMultiAccountProviderAccounts(raw: unknown): MultiAccountProviderAccountsResponse {
  const ctx = 'GET /api/v1/auth/provider-accounts'
  const rec = expectWireRecord(raw, ctx)
  const provider_accounts = 'provider_accounts' in rec && rec.provider_accounts !== undefined
    ? expectOptionalRecordArrayField<MultiAccountProviderAccount>(rec, 'provider_accounts', ctx)
    : undefined
  const accounts = 'accounts' in rec && rec.accounts !== undefined
    ? expectOptionalRecordArrayField<MultiAccountProviderAccount>(rec, 'accounts', ctx)
    : undefined
  const runtimes = expectOptionalRecordArrayField<NonNullable<MultiAccountProviderAccountsResponse['runtimes']>[number]>(
    rec,
    'runtimes',
    ctx,
  )
  return { ...(rec as unknown as MultiAccountProviderAccountsResponse), provider_accounts, accounts, runtimes }
}

export function decodeMultiAccountIntegrations(raw: unknown): MultiAccountIntegrationsResponse {
  const ctx = 'GET /api/v1/auth/integrations'
  const rec = expectWireRecord(raw, ctx)
  const rawIntegrations = expectOptionalArrayField<unknown>(rec, 'integrations', ctx)
  const integrations = rawIntegrations.map((item, idx) => {
    if (!isJsonRecord(item)) {
      throw new Error(`${ctx}: "integrations[${idx}]" 항목은 객체여야 합니다 (${describeWireType(item)} 수신).`)
    }
    const connect = expectOptionalStringArrayField(item, 'connect', `${ctx} integrations[${idx}]`)
    const models = expectOptionalStringArrayField(item, 'models', `${ctx} integrations[${idx}]`)
    return { ...(item as unknown as MultiAccountIntegration), connect, models }
  })
  return { ...(rec as unknown as MultiAccountIntegrationsResponse), integrations }
}
// ── View SSE ──

function waitForSseRetry(attempt: number, serverFloorMs: number | null, signal: AbortSignal): Promise<boolean> {
  if (signal.aborted) return Promise.resolve(false)
  return new Promise<boolean>((resolve) => {
    const onAbort = () => {
      cancelRetry()
      resolve(false)
    }
    const cancelRetry = scheduleSseRetry(attempt, serverFloorMs, () => {
      signal.removeEventListener('abort', onAbort)
      resolve(!signal.aborted)
    })
    signal.addEventListener('abort', onAbort, { once: true })
  })
}

export function openViewSseStream(
  url: string,
  signal: AbortSignal,
  onFrame: (frame: ObserverFrame) => void,
  onStatus?: (status: 'open' | 'error' | 'closed', detail?: string) => void,
  fetchImpl: typeof fetch = globalThis.fetch,
): void {
  if (!canAccessMemberWorkspace(authSession.peek())) return
  const startEpoch = currentSessionEpoch()
  if (!getObserverSseInstanceId()) {
    onStatus?.('closed', 'observer_instance_pending')
    return
  }
  const resolvedUrl = resolveWorkspaceUrl(url)

  void (async () => {
    let attempt = 0
    let retryMs: number | null = null
    while (!signal.aborted && isEpochCurrent(startEpoch)) {
      const sseInstanceId = getObserverSseInstanceId()
      if (!sseInstanceId) {
        onStatus?.('closed', 'observer_instance_pending')
        return
      }
      const headers: Record<string, string> = {
        Accept: 'text/event-stream',
        [OBSERVER_INSTANCE_HEADER]: sseInstanceId,
      }

      let shouldReconnect = false
      try {
        const res = await fetchImpl(resolvedUrl, {
          method: 'GET',
          credentials: 'same-origin',
          headers,
          signal,
        })
        if (signal.aborted || !isEpochCurrent(startEpoch)) return
        if (!isSseResponse(res)) {
          onStatus?.('error', `HTTP ${res.status}`)
          shouldReconnect =
            transientReadStatus(res.status) || (res.status === 200 && !res.body)
        } else {
          const idleTimeoutMs = readObserverIdleTimeout(res.headers)
          if (res.headers.get(OBSERVER_INSTANCE_HEADER) !== sseInstanceId
            || getObserverSseInstanceId() !== sseInstanceId || idleTimeoutMs === undefined) {
            void res.body.cancel().catch(() => {})
            onStatus?.('error', 'observer_invalid_handshake')
            return
          }
          attempt = 0
          onStatus?.('open')
          await readSse(
            res.body,
            (event, rawData, id) => {
              if (!signal.aborted && isEpochCurrent(startEpoch) && getObserverSseInstanceId() === sseInstanceId) {
                onFrame(observerFrame(event, rawData, id))
              }
            },
            { signal, idleTimeoutMs, onRetry: ms => { retryMs = ms } },
          )
          if (!signal.aborted && isEpochCurrent(startEpoch)) {
            onStatus?.('closed')
            shouldReconnect = true
          }
        }
      } catch (err) {
        if (!signal.aborted && isEpochCurrent(startEpoch)) {
          onStatus?.('error', err instanceof Error ? err.message : String(err))
          shouldReconnect = true
        }
      }

      if (!shouldReconnect || signal.aborted || !isEpochCurrent(startEpoch)) return
      const okToRetry = await waitForSseRetry(attempt++, retryMs, signal)
      if (!okToRetry || !isEpochCurrent(startEpoch)) return
    }
  })()
}
