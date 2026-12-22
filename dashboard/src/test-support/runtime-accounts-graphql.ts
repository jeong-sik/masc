/**
 * Test fixture converter from `ProviderUsageScope[]` to the GraphQL wire
 * envelope of `OperatorAccountsReadRuntimeAccountsQuery` (`Query.runtimeAccounts`).
 */

import type { ProviderUsageScope } from '../workspaces/runtime/types'

export const RUNTIME_ACCOUNTS_GQL_OP = 'OperatorAccountsReadRuntimeAccountsQuery'

export function isRuntimeAccountsGqlUrl(url: string): boolean {
  return url.includes('/graphql') && url.includes(RUNTIME_ACCOUNTS_GQL_OP)
}

function usageSourceGql(source: string): string {
  switch (source) {
    case 'claude_code.rate_limit_event':
      return 'CLAUDE_CODE_RATE_LIMIT_EVENT'
    case 'codex.account_rate_limits_updated':
      return 'CODEX_ACCOUNT_RATE_LIMITS_UPDATED'
    case 'codex.account_rate_limits_read':
      return 'CODEX_ACCOUNT_RATE_LIMITS_READ'
    case 'openrouter.key':
      return 'OPENROUTER_KEY_READ'
    case 'openrouter.credits':
      return 'OPENROUTER_CREDITS_READ'
    case 'zai.quota_limit':
      return 'ZAI_QUOTA_LIMIT_READ'
    case 'kimi_coding.usages':
      return 'KIMI_CODING_USAGES_READ'
    case 'ollama.balance':
      return 'OLLAMA_BALANCE_READ'
    case 'deepseek.balance':
      return 'DEEPSEEK_BALANCE_READ'
    case 'antigravity.usage':
      return 'ANTIGRAVITY_USAGE_READ'
    case 'muse.usage':
      return 'MUSE_USAGE_READ'
    case 'opencode_go.usage':
      return 'OPENCODE_GO_USAGE_READ'
    default:
      return 'CLAUDE_CODE_RATE_LIMIT_EVENT'
  }
}

export function runtimeAccountsGqlBody(
  rows: readonly ProviderUsageScope[],
  since = 1_700_000_000,
): { readonly data: { readonly runtimeAccounts: readonly unknown[] } } {
  return {
    data: {
      runtimeAccounts: rows.map((row) => ({
        label: row.scope,
        scopeId: row.scope_id,
        credentialSource:
          row.credential_source.kind === 'env'
            ? { __typename: 'RuntimeAccountCredentialEnv', name: row.credential_source.name }
            : row.credential_source.kind === 'file'
              ? { __typename: 'RuntimeAccountCredentialFile', path: row.credential_source.path }
              : row.credential_source.kind === 'official_client_home'
                ? {
                    __typename: 'RuntimeAccountCredentialOfficialClientHome',
                    client: row.credential_source.client,
                    home: row.credential_source.home,
                  }
                : {
                    __typename: 'RuntimeAccountCredentialProviderRow',
                    provider: row.credential_source.provider,
                  },
        runtimeIds: [...row.runtime_ids],
        credentialState: row.credential_state.toUpperCase(),
        providers: row.providers.map((p) => ({
          providerId: p.id,
          displayName: p.display_name,
        })),
        usage:
          row.state === 'not_reported_since_start'
            ? { __typename: 'RuntimeAccountUsageNotReported', since }
            : row.state === 'reported_no_windows'
              ? {
                  __typename: 'RuntimeAccountUsageReportedNoWindows',
                  source: usageSourceGql(row.source ?? 'claude_code.rate_limit_event'),
                  observedAt: row.observed_at ?? since,
                }
              : {
                  __typename: 'RuntimeAccountUsageReported',
                  windows: row.windows.map((w) => ({
                    limitId: w.limit_id,
                    modelGroup: w.model_group ?? null,
                    window:
                      w.window.kind === 'five_hour'
                        ? { __typename: 'UsageWindowKindNamed', name: 'FIVE_HOUR' }
                        : w.window.kind === 'seven_day'
                          ? { __typename: 'UsageWindowKindNamed', name: 'SEVEN_DAY' }
                          : w.window.kind === 'duration_minutes'
                            ? { __typename: 'UsageWindowKindMinutes', minutes: w.window.minutes }
                            : { __typename: 'UsageWindowKindLabel', label: w.window.label },
                    utilization:
                      w.utilization.unit === 'fraction'
                        ? { __typename: 'UsageUtilizationFraction', fraction: w.utilization.value }
                        : w.utilization.unit === 'percent'
                          ? { __typename: 'UsageUtilizationPercent', percent: w.utilization.value }
                          : w.utilization.unit === 'usd'
                            ? { __typename: 'UsageUtilizationUsd', used: w.utilization.value, limit: w.utilization.limit }
                            : w.utilization.unit === 'credit_balance'
                              ? {
                                  __typename: 'UsageUtilizationCreditBalance',
                                  currency: w.utilization.currency,
                                  total: w.utilization.total,
                                  remaining: w.utilization.remaining,
                                }
                              : w.utilization.unit === 'credit_overage'
                                ? { __typename: 'UsageUtilizationCreditOverage', inUse: w.utilization.in_use }
                                : {
                                    __typename: 'UsageUtilizationCreditMark',
                                    mark: w.utilization.unit === 'credit_unlimited' ? 'UNLIMITED' : 'RETRACTED',
                                  },
                    resetsAt: w.resets_at,
                    observedAt: w.observed_at,
                    source: usageSourceGql(w.source),
                    role: w.role.toUpperCase(),
                  })),
                },
        standing:
          row.standing === null
            ? null
            : {
                state: row.standing.state.toUpperCase(),
                cause: row.standing.cause ? row.standing.cause.toUpperCase() : null,
                until:
                  row.standing.until !== null && row.standing.until_by !== null
                    ? { at: row.standing.until, by: row.standing.until_by.toUpperCase() }
                    : null,
              },
        accountFactNotedAt: row.account_fact_noted_at,
      })),
    },
  }
}

export function runtimeAccountsForbiddenGqlBody(message: string) {
  return {
    data: null,
    errors: [
      {
        message,
        extensions: { code: 'FORBIDDEN' },
      },
    ],
  }
}

export const PROVIDER_USAGE_HISTORY_GQL_OP = 'ProviderUsageHistoryReadQuery'

export function isProviderUsageHistoryGqlUrl(url: string, days?: number): boolean {
  if (!url.includes('/graphql') || !url.includes(PROVIDER_USAGE_HISTORY_GQL_OP)) return false
  if (days === undefined) return true
  try {
    const parsed = new URL(url, 'http://localhost')
    const rawVars = parsed.searchParams.get('variables')
    if (rawVars) {
      const vars = JSON.parse(rawVars) as Record<string, unknown>
      return vars.days === days
    }
  } catch {
    // Fall through
  }
  return false
}

export function providerUsageHistoryDaysOfUrl(url: string): number | null {
  try {
    const parsed = new URL(url, 'http://localhost')
    const rawVars = parsed.searchParams.get('variables')
    if (!rawVars) return null
    const vars = JSON.parse(rawVars) as Record<string, unknown>
    return typeof vars.days === 'number' ? vars.days : null
  } catch {
    return null
  }
}

export function providerUsageHistoryUnavailableGqlBody(reason: string) {
  return {
    data: {
      providerUsageHistory: {
        __typename: 'ProviderUsageHistoryUnavailable',
        reason,
      },
    },
  }
}

function historyUnitGql(unit: unknown): string {
  switch (unit) {
    case 'fraction':
      return 'FRACTION'
    case 'percent':
      return 'PERCENT'
    case 'usd':
      return 'USD'
    case 'credit_balance':
      return 'CREDIT_BALANCE'
    case 'credit_unlimited':
      return 'CREDIT_UNLIMITED'
    case 'credit_overage':
      return 'CREDIT_OVERAGE'
    default:
      return typeof unit === 'string' ? unit.toUpperCase() : 'FRACTION'
  }
}

/**
 * Converts a legacy `/api/v1/dashboard/provider-usage-history` JSON payload
 * into the GraphQL wire envelope of `ProviderUsageHistoryReadQuery`.
 */
export function providerUsageHistoryFromLegacy(raw: Record<string, unknown>) {
  if (raw.state === 'unavailable') {
    return providerUsageHistoryUnavailableGqlBody(
      typeof raw.reason === 'string' ? raw.reason : 'unavailable',
    )
  }
  const points = Array.isArray(raw.points) ? raw.points : []
  const reportedNoWindows = Array.isArray(raw.reported_no_windows) ? raw.reported_no_windows : []
  return {
    data: {
      providerUsageHistory: {
        __typename: 'ProviderUsageHistoryReady',
        days: typeof raw.days === 'number' ? raw.days : 7,
        generatedAt: typeof raw.generated_at === 'number' ? raw.generated_at : 1_800_000_000,
        sampling:
          typeof raw.sampling === 'string'
            ? raw.sampling
            : 'latest_provider_report_per_utc_day',
        unreadableReports: typeof raw.unreadable_reports === 'number' ? raw.unreadable_reports : 0,
        reportedNoWindows: reportedNoWindows.map((r) => {
          const rec = (r && typeof r === 'object' ? r : {}) as Record<string, unknown>
          return {
            scopeId: typeof rec.scope_id === 'string' ? rec.scope_id : '',
            observedAt: typeof rec.observed_at === 'number' ? rec.observed_at : 0,
          }
        }),
        points: points.map((p) => {
          const rec = (p && typeof p === 'object' ? p : {}) as Record<string, unknown>
          return {
            scopeId: typeof rec.scope_id === 'string' ? rec.scope_id : '',
            source: typeof rec.source === 'string' ? rec.source : '',
            kind: typeof rec.kind === 'string' ? rec.kind : '',
            limitId: typeof rec.limit_id === 'string' ? rec.limit_id : null,
            observedAt: typeof rec.observed_at === 'number' ? rec.observed_at : 0,
            resetsAt: typeof rec.resets_at === 'number' ? rec.resets_at : null,
            unit: historyUnitGql(rec.unit),
            value: typeof rec.value === 'number' ? rec.value : null,
            limit: typeof rec.limit === 'number' ? rec.limit : null,
            currency: typeof rec.currency === 'string' ? rec.currency : null,
            total: typeof rec.total === 'number' ? rec.total : null,
            remaining: typeof rec.remaining === 'number' ? rec.remaining : null,
            inUse: typeof rec.in_use === 'boolean' ? rec.in_use : null,
          }
        }),
      },
    },
  }
}
