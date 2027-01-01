/**
 * Lightweight Lane Add-on wire contract and cache-key constants shared with the
 * app shell (`shell/lane-addon-menu.ts`). Kept free of Relay/API fetchers so
 * importing these symbols from boot code never pulls runtime queries into `app-core`.
 */

import { isNonBlank, isRecord } from '../../lib/type-guards'

export interface LaneAddonReadingSpec {
  readonly lane_id: string
  readonly path: readonly string[]
  readonly label: string
  readonly unit: string | null
  readonly format: 'text' | 'number' | 'boolean' | 'json' | 'url'
}

/** HTTP responses observed while resolving one Add-on model request.
 * Earlier servers report only the job and the rate limit flag. */
export interface LaneAddonModelAttempt {
  readonly job: string
  readonly http_429_observed: boolean
  readonly http_401_observed?: boolean
  readonly http_403_observed?: boolean
}

export interface LaneAddonInstanceRow {
  readonly package?: {
    readonly id?: string
    /** The package's accepted installation settings, when returned with a full snapshot. */
    readonly binding_schema?: unknown
    readonly action_tool?: string | null
    /** The tools the package offers to Keepers. Null when the record holds no list of names (`lane-addons-relay.ts`). */
    readonly exported_tools?: readonly string[] | null
    readonly presentation?: {
      readonly description: string | null
      readonly readings: readonly LaneAddonReadingSpec[]
      /** Absent when the package declares no row action; parsed by `addon-row-actions.ts`. */
      readonly actions?: unknown
      readonly study?: unknown
    }
    /** Wire values the rack model parses (`addon-rack.ts`); nothing reads them before that. */
    readonly outputs?: unknown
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
  /** The server's verdict on each declared row action; null while no action schema is advertised. */
  readonly row_actions?: unknown
  readonly host_requests?: {
    readonly cycles?: number
    readonly can_retry_binding?: boolean
    readonly waiting_complete?: boolean
    readonly waiting?: readonly {
      readonly request_id: string
      readonly reason: Record<string, unknown>
      /** This attempt only. Absent on earlier servers and before lane resolution. */
      readonly model?: LaneAddonModelAttempt
    }[]
    readonly issue?: Record<string, unknown> | null
  }
}

/** A worker that runs now and takes calls: live, attached or observing, not being retired, and known by its
 *  instance and incarnation. */
export type WorkerPresence = Partial<Record<'runtime_presence' | 'stopping' | 'phase' | 'incarnation' | 'instance_id', unknown>>

export function isServingWorker(instance: WorkerPresence): boolean {
  return instance.runtime_presence === 'live' && instance.stopping === false
    && isRecord(instance.phase) && (instance.phase.kind === 'attached' || instance.phase.kind === 'observing')
    && isNonBlank(instance.incarnation) && isNonBlank(instance.instance_id)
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
  /** The declaration revision this worker is actually running. */
  readonly applied_revision?: string | null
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
 * Resource cache key of the Add-ons tab's Relay `Query.laneAddons` read. The
 * shell's Lane Add-on menu reads the same entry instead of sending its own.
 */
export const LANE_ADDONS_CACHE_KEY = 'runtime:lane-addons'
export const LANE_ADDONS_RETAINED_CACHE_KEY = 'runtime:lane-addons:retained'

/** Cache options every reader of {@link LANE_ADDONS_CACHE_KEY} passes, so the
 *  entry keeps one TTL and topic set. */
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
