// MASC Dashboard — shared feed/telemetry types and decoders.
// Consumed across logs, execution, tool-stats, and telemetry domains.

import { asBoolean, asNonEmptyString, asNumber, asRecordArray, asString } from '../lib/json-coerce'
import { isRecord } from '../lib/type-guards'

export type TelemetryFreshnessMetadata = {
  source?: string
  producer?: string
  durable_store?: string
  dashboard_surface?: string
  dashboard_surface_envelope?: DashboardSurfaceEnvelope | null
  freshness_slo_s?: number | null
  latest_ts_unix?: number | null
  latest_ts_iso?: string | null
  latest_age_s?: number | null
  health?: string
  stale_reason?: string | null
  entry_count?: number
  exists?: boolean
  coverage_gaps?: TelemetryCoverageGap[]
  coverage_gap_count?: number
  // Count of gaps not yet recovered (source latest_ts < gap ts), distinct from
  // the total coverage_gap_count — the actionable "still failing" number.
  active_coverage_gap_count?: number
}

export type DashboardSurfaceEnvelope = {
  schema?: string
  schema_version?: number
  surface?: string
  source?: string
  generated_at_iso?: string
  cache?: {
    state?: string
    key?: string | null
    ttl_s?: number | null
    stale?: boolean
    stale_reason?: string | null
    latest_age_s?: number | null
    health?: string | null
  }
}

export type TelemetryCoverageGap = {
  schema?: string
  ts?: number
  ts_iso?: string | null
  source?: string
  producer?: string
  durable_store?: string
  dashboard_surface?: string
  stale_reason?: string
  keeper_name?: string | null
  trace_id?: string | null
  error?: string | null
  // backend-classified typed tag. Values are the short tags
  // from `System_error_class.to_short_tag` ("fd_exhaustion" /
  // "disk_exhaustion" / "permission_denied" / "connection_refused" /
  // "timeout" / "other"). Null means the row carries no classification --
  // consumers read no hint rather than matching substrings in `error`.
  error_class?: string | null
}

function decodeDashboardSurfaceEnvelope(raw: unknown): DashboardSurfaceEnvelope | null {
  if (!isRecord(raw)) return null
  const cache = isRecord(raw.cache)
    ? {
        state: asString(raw.cache.state),
        key: asNonEmptyString(raw.cache.key),
        ttl_s: asNumber(raw.cache.ttl_s),
        stale: asBoolean(raw.cache.stale),
        stale_reason: asNonEmptyString(raw.cache.stale_reason),
        latest_age_s: asNumber(raw.cache.latest_age_s),
        health: asNonEmptyString(raw.cache.health),
      }
    : undefined
  return {
    schema: asString(raw.schema),
    schema_version: asNumber(raw.schema_version),
    surface: asString(raw.surface),
    source: asString(raw.source),
    generated_at_iso: asString(raw.generated_at_iso),
    cache,
  }
}

function decodeTelemetryCoverageGap(raw: unknown): TelemetryCoverageGap | null {
  if (!isRecord(raw)) return null
  return {
    schema: asString(raw.schema),
    ts: asNumber(raw.ts),
    ts_iso: asNonEmptyString(raw.ts_iso),
    source: asString(raw.source),
    producer: asString(raw.producer),
    durable_store: asString(raw.durable_store),
    dashboard_surface: asString(raw.dashboard_surface),
    stale_reason: asString(raw.stale_reason),
    keeper_name: asNonEmptyString(raw.keeper_name),
    trace_id: asNonEmptyString(raw.trace_id),
    error: asNonEmptyString(raw.error),
    error_class: asNonEmptyString(raw.error_class),
  }
}

export function decodeTelemetryFreshnessMetadata(raw: Record<string, unknown>): TelemetryFreshnessMetadata {
  const coverageGaps = asRecordArray(raw.coverage_gaps)
    .map(decodeTelemetryCoverageGap)
    .filter((gap): gap is TelemetryCoverageGap => gap !== null)
  return {
    source: asString(raw.source),
    producer: asString(raw.producer),
    durable_store: asString(raw.durable_store),
    dashboard_surface: asString(raw.dashboard_surface),
    dashboard_surface_envelope: decodeDashboardSurfaceEnvelope(raw.dashboard_surface_envelope),
    freshness_slo_s: asNumber(raw.freshness_slo_s),
    latest_ts_unix: asNumber(raw.latest_ts_unix),
    latest_ts_iso: asNonEmptyString(raw.latest_ts_iso),
    latest_age_s: asNumber(raw.latest_age_s),
    health: asString(raw.health),
    stale_reason: asNonEmptyString(raw.stale_reason),
    entry_count: asNumber(raw.entry_count),
    exists: asBoolean(raw.exists),
    coverage_gaps: coverageGaps,
    coverage_gap_count: asNumber(raw.coverage_gap_count, coverageGaps.length),
    active_coverage_gap_count: asNumber(raw.active_coverage_gap_count),
  }
}
