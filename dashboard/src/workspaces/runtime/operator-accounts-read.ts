/**
 * The operator's provider accounts, which only an Admin reads (RFC
 * operator-quota-under-accounts §4.2). Two routes sit behind the same
 * permission:
 *
 * - GET /api/v1/runtime/accounts: each account's usage windows, where its
 *   credential lives, and the runtimes that use it.
 * - GET /api/v1/dashboard/provider-usage-history?days=1|7|14: the daily
 *   readings of the same accounts, joined by `scope_id`.
 *
 * A session that is not Admin sends neither request; the server would answer
 * 403. A 403 to an Admin session is a failed read like any other: the
 * transport re-checks the role on a 403, and a session that lost Admin moves
 * to a new epoch, where these reads answer absent.
 *
 * Quotas and Efficiency read both routes through these functions, so each
 * answer has one cache entry whichever of the two opens first. Pulse reads
 * the accounts here too, but reads the usage history under its own key and
 * decoder (`pulse:usage:<window>` in pulse-data.ts).
 */

import { authSession, canAccessAdmin, type AuthSession } from '../../core/auth'
import { apiGet } from '../../core/transport'
import {
  observedAbsent,
  resourceCache,
  type FetchReason,
  type Observed,
} from '../../core/resource-cache'
import {
  parseProviderUsageHistoryResponse,
  type ProviderUsageHistoryResponse,
} from '../../api/provider-usage-history'
import type { RuntimeAccountsPayload } from './types'

const RUNTIME_ACCOUNTS_KEY = 'runtime:accounts'

/** The accounts document changes when a usage report is recorded
 *  (`provider_usage`) or the runtime config changes, which adds, drops or
 *  re-points accounts (`runtime_config`, which the observer also derives from
 *  every `runtime_config_changed` event). The `runtime_resolved` observation
 *  also comes for every standing change, which moves the runtime document,
 *  not this one, so it is not a topic here. */
export const RUNTIME_ACCOUNTS_TOPICS: readonly string[] = [
  'provider_usage',
  'runtime_config',
]

const PROVIDER_USAGE_HISTORY_TOPICS: readonly string[] = ['provider_usage']

const NEEDS_ADMIN = 'operator_accounts_need_admin'

/** The line a session that is not Admin sees where the operator accounts are. */
export const OPERATOR_ACCOUNTS_ADMIN_ONLY = '운영자 계정 한도는 admin 만 봅니다'

export function canReadOperatorAccounts(session: AuthSession): boolean {
  return canAccessAdmin(session)
}

export function loadRuntimeAccounts(reason: FetchReason): Promise<Observed<RuntimeAccountsPayload>> {
  if (!canReadOperatorAccounts(authSession.peek())) {
    return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  }
  return resourceCache.fetch<RuntimeAccountsPayload>(
    RUNTIME_ACCOUNTS_KEY,
    async (signal) => {
      const { parseRuntimeAccountsResponse } = await import('../../api/schemas/runtime-accounts')
      return apiGet<RuntimeAccountsPayload>('/api/v1/runtime/accounts', {
        signal,
        decode: parseRuntimeAccountsResponse,
      })
    },
    // A passing error (a 5xx, a dropped connection) keeps the last accounts
    // read, marked stale with the error, as Pulse kept them when they came in
    // the runtime document.
    { ttlMs: 15_000, topics: RUNTIME_ACCOUNTS_TOPICS, reason, retainOnRetryableError: true },
  )
}

/** A session that lost Admin after the read sees no account. */
export function readRuntimeAccounts(): Observed<RuntimeAccountsPayload> {
  if (!canReadOperatorAccounts(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observe<RuntimeAccountsPayload>(RUNTIME_ACCOUNTS_KEY).value
}

function providerUsageHistoryKey(days: 1 | 7 | 14): string {
  return `runtime:provider-usage-history:${days}`
}

export function loadProviderUsageHistory(
  days: 1 | 7 | 14,
  reason: FetchReason,
): Promise<Observed<ProviderUsageHistoryResponse>> {
  if (!canReadOperatorAccounts(authSession.peek())) {
    return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  }
  return resourceCache.fetch<ProviderUsageHistoryResponse>(
    providerUsageHistoryKey(days),
    (signal) => apiGet<ProviderUsageHistoryResponse>(`/api/v1/dashboard/provider-usage-history?days=${days}`, {
      signal,
      decode: parseProviderUsageHistoryResponse,
    }),
    { ttlMs: 30_000, topics: PROVIDER_USAGE_HISTORY_TOPICS, reason },
  )
}

export function readProviderUsageHistory(days: 1 | 7 | 14): Observed<ProviderUsageHistoryResponse> {
  if (!canReadOperatorAccounts(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observe<ProviderUsageHistoryResponse>(providerUsageHistoryKey(days)).value
}
