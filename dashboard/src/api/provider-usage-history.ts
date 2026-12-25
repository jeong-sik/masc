// MASC Dashboard — provider usage history Relay reader and decoder.
//
// Backend: lib/graphql_runtime_tools_usage.ml (Query.providerUsageHistory)
//
// One reading per window per UTC day. The utilization units mirror
// lib/runtime/runtime_provider_usage_window.ml; the history drops
// credit_retracted before it answers, so six units reach this decoder.
// A reading the decoder cannot read is counted in `undecodable_points`, not
// turned into a zero reading. An unknown result variant or invalid envelope
// fails the read instead of drawing an empty chart.

import { graphql } from 'relay-runtime'
import type {
  ProviderUsageHistoryReadQuery,
  ProviderUsageHistoryReadQuery$data,
  ProviderUsageUtilizationUnit,
} from '../__generated__/ProviderUsageHistoryReadQuery.graphql'
import { fetchRelaySnapshot, type FetchRelayQueryOptions } from '../core/relay-environment'
import type { ApiError } from '../core/transport'
import { err, ok, type Result } from '../lib/result'
import type { ProviderUsageWindowKind } from '../workspaces/runtime/types'
import { windowKindOf } from '../workspaces/runtime/window-kind-read'

export const providerUsageHistoryReadQuery = graphql`
  query ProviderUsageHistoryReadQuery($days: Int) {
    providerUsageHistory(days: $days) {
      __typename
      ... on ProviderUsageHistoryUnavailable {
        reason
      }
      ... on ProviderUsageHistoryReady {
        days
        generatedAt
        sampling
        unreadableReports
        reportedNoWindows {
          scopeId
          observedAt
        }
        points {
          scopeId
          source
          kind {
            __typename
            ... on UsageWindowKindNamed {
              name
            }
            ... on UsageWindowKindMinutes {
              minutes
            }
            ... on UsageWindowKindLabel {
              label
              limit
            }
          }
          limitId
          observedAt
          resetsAt
          unit
          value
          limit
          currency
          total
          remaining
          inUse
        }
      }
    }
  }
`

export type ProviderUsageUtilization =
  | { readonly unit: 'fraction'; readonly value: number }
  | { readonly unit: 'percent'; readonly value: number }
  | { readonly unit: 'usd'; readonly value: number; readonly limit: number | null }
  | {
      readonly unit: 'credit_balance'
      readonly currency: string
      readonly total: number | null
      readonly remaining: number
    }
  | { readonly unit: 'credit_unlimited' }
  | { readonly unit: 'credit_overage'; readonly in_use: boolean }

export interface ProviderUsageHistoryPoint {
  readonly scope_id: string
  readonly source: string
  readonly window: ProviderUsageWindowKind
  readonly limit_id: string | null
  /** Unix seconds the provider reported this reading. */
  readonly observed_at: number
  /** Unix seconds the window resets; `null` when the provider did not say. */
  readonly resets_at: number | null
  readonly utilization: ProviderUsageUtilization
}

export interface ProviderUsageReportedNoWindows {
  readonly scope_id: string
  readonly observed_at: number
}

export type ProviderUsageHistoryResponse =
  | { readonly state: 'unavailable'; readonly reason: string }
  | {
      readonly state: 'ready'
      readonly days: number
      readonly generated_at: number
      readonly sampling: string
      /** Journal reports the server could not read. */
      readonly unreadable_reports: number
      /** Scope-days whose latest report stated no window at all. */
      readonly reported_no_windows: readonly ProviderUsageReportedNoWindows[]
      readonly points: readonly ProviderUsageHistoryPoint[]
      /** Points this decoder could not read (identity, window, time or unit). */
      readonly undecodable_points: number
    }

export type ProviderUsageHistoryRelayResult =
  ProviderUsageHistoryReadQuery$data['providerUsageHistory']

type ReadyResult = Extract<ProviderUsageHistoryRelayResult, { readonly __typename: 'ProviderUsageHistoryReady' }>
type RelayPoint = ReadyResult['points'][number]
type RelayReportedNoWindows = ReadyResult['reportedNoWindows'][number]

function fail(message: string): never {
  throw new Error(`Invalid provider usage history response: ${message}`)
}

function finite(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

function nonEmpty(value: unknown): string | null {
  return typeof value === 'string' && value !== '' ? value : null
}

type NullableNumber = { readonly ok: true; readonly value: number | null } | { readonly ok: false }

function nullableNumber(value: unknown): NullableNumber {
  if (value === null || value === undefined) return { ok: true, value: null }
  const n = finite(value)
  return n === null ? { ok: false } : { ok: true, value: n }
}

function decodeUtilization(pt: RelayPoint): ProviderUsageUtilization | null {
  const unit: ProviderUsageUtilizationUnit = pt.unit
  switch (unit) {
    case 'FRACTION': {
      const value = finite(pt.value)
      return value === null ? null : { unit: 'fraction', value }
    }
    case 'PERCENT': {
      const value = finite(pt.value)
      return value === null ? null : { unit: 'percent', value }
    }
    case 'USD': {
      const value = finite(pt.value)
      const limit = nullableNumber(pt.limit)
      return value === null || !limit.ok ? null : { unit: 'usd', value, limit: limit.value }
    }
    case 'CREDIT_BALANCE': {
      const currency = nonEmpty(pt.currency)
      const remaining = finite(pt.remaining)
      const total = nullableNumber(pt.total)
      if (currency === null || remaining === null || !total.ok) return null
      return { unit: 'credit_balance', currency, total: total.value, remaining }
    }
    case 'CREDIT_UNLIMITED':
      return { unit: 'credit_unlimited' }
    case 'CREDIT_OVERAGE':
      return typeof pt.inUse === 'boolean' ? { unit: 'credit_overage', in_use: pt.inUse } : null
    case '%future added value':
      return null
    default: {
      const exhaustive: never = unit
      void exhaustive
      return null
    }
  }
}

function decodePoint(pt: RelayPoint): ProviderUsageHistoryPoint | null {
  const scopeId = nonEmpty(pt.scopeId)
  const source = nonEmpty(pt.source)
  const window = windowKindOf(pt.kind)
  const observedAt = finite(pt.observedAt)
  const resetsAt = nullableNumber(pt.resetsAt)
  const utilization = decodeUtilization(pt)
  const limitId = pt.limitId === null || pt.limitId === undefined ? null : nonEmpty(pt.limitId)
  if (
    scopeId === null
    || source === null
    || window === null
    || observedAt === null
    || !resetsAt.ok
    || utilization === null
  ) {
    return null
  }
  if (pt.limitId != null && limitId === null) return null
  return {
    scope_id: scopeId,
    source,
    window,
    limit_id: limitId,
    observed_at: observedAt,
    resets_at: resetsAt.value,
    utilization,
  }
}

function decodeReportedNoWindows(row: RelayReportedNoWindows, index: number): ProviderUsageReportedNoWindows {
  const scopeId = nonEmpty(row.scopeId)
  const observedAt = finite(row.observedAt)
  if (scopeId === null || observedAt === null) {
    fail(`reportedNoWindows[${index}] needs scopeId and observedAt`)
  }
  return { scope_id: scopeId, observed_at: observedAt }
}

export function decodeProviderUsageHistoryResult(
  result: ProviderUsageHistoryRelayResult,
): ProviderUsageHistoryResponse {
  switch (result.__typename) {
    case 'ProviderUsageHistoryUnavailable': {
      const reason = nonEmpty(result.reason)
      if (reason === null) fail('unavailable response needs a reason')
      return { state: 'unavailable', reason }
    }
    case 'ProviderUsageHistoryReady': {
      const days = finite(result.days)
      const generatedAt = finite(result.generatedAt)
      const sampling = nonEmpty(result.sampling)
      const unreadable = result.unreadableReports
      if (days === null || generatedAt === null || sampling === null) {
        fail('days, generatedAt and sampling are required')
      }
      if (!Number.isSafeInteger(unreadable) || unreadable < 0) {
        fail('unreadableReports must be a non-negative integer')
      }
      const points: ProviderUsageHistoryPoint[] = []
      let undecodable = 0
      for (const pt of result.points) {
        const decoded = decodePoint(pt)
        if (decoded === null) undecodable += 1
        else points.push(decoded)
      }
      return {
        state: 'ready',
        days,
        generated_at: generatedAt,
        sampling,
        unreadable_reports: unreadable,
        reported_no_windows: result.reportedNoWindows.map(decodeReportedNoWindows),
        points,
        undecodable_points: undecodable,
      }
    }
    case '%other':
      fail(`unknown ProviderUsageHistoryResult variant ${result.__typename}`)
    default: {
      const exhaustive: never = result
      fail(
        `unknown ProviderUsageHistoryResult variant ${String((exhaustive as { readonly __typename?: unknown }).__typename ?? 'unknown')}`,
      )
    }
  }
}

export async function fetchProviderUsageHistory(
  days: 1 | 7 | 14,
  opts: FetchRelayQueryOptions = {},
): Promise<Result<ProviderUsageHistoryResponse, ApiError>> {
  const res = await fetchRelaySnapshot<ProviderUsageHistoryReadQuery>(
    providerUsageHistoryReadQuery,
    { days },
    opts,
  )
  if (!res.ok) return res
  try {
    return ok(decodeProviderUsageHistoryResult(res.value.providerUsageHistory))
  } catch (cause) {
    return err({
      kind: 'decode',
      status: null,
      code: 'decode_error',
      message: cause instanceof Error ? cause.message : String(cause),
      retryable: false,
      cause,
    })
  }
}
