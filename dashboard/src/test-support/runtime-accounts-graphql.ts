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
