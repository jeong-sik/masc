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
 * 403. The Quotas, Efficiency and Pulse views load through these functions,
 * so each answer has one cache key whichever view opens first.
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
 *  re-points accounts (`runtime_config`, and `runtime_resolved` for a reload).
 *  A standing change moves the runtime document, not this one. */
export const RUNTIME_ACCOUNTS_TOPICS: readonly string[] = [
  'runtime_resolved',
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

/** The server refused the read as not Admin (HTTP 403): the session lost Admin
 *  after it was read. The view says who may read, not that the read broke. */
export function refusedAsNotAdmin(observed: Observed<unknown>): boolean {
  return observed.kind === 'failed' && observed.error.kind === 'forbidden'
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
    { ttlMs: 15_000, topics: RUNTIME_ACCOUNTS_TOPICS, reason },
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
