/**
 * The two reads of Account → 제공자 계정: the person's provider accounts
 * (GET /api/v1/auth/provider-accounts) and what each provider takes
 * (GET /api/v1/auth/integrations). Both read again when the observer stream
 * names provider accounts or config, and after a reconnect or resync.
 */

import { useEffect } from 'react'
import {
  apiGet,
  authSession,
  canAccessMemberWorkspace,
  resourceCache,
  sessionEpoch,
  type Observed,
} from '../../core'
import { INTEGRATIONS_KEY, loadIntegrations } from '../provider-credentials/integrations-read'
import { useStreamRefresh } from '../provider-credentials/stream-refresh'
import {
  decodeMultiAccountProviderAccounts,
  type MultiAccountIntegration,
  type MultiAccountIntegrationsResponse,
  type MultiAccountProviderAccount,
  type MultiAccountProviderAccountsResponse,
} from '../runtime/types'

export const PROVIDER_ACCOUNTS_KEY = 'account:provider-accounts'
const WATCHED_TOPICS: ReadonlySet<string> = new Set(['provider_accounts', 'config', 'dataset_invalidation'])

export function loadProviderAccounts(reason: 'mount' | 'sse' | 'manual'): Promise<unknown> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()
  return Promise.all([
    resourceCache.fetch<MultiAccountProviderAccountsResponse>(
      PROVIDER_ACCOUNTS_KEY,
      (signal) => apiGet<MultiAccountProviderAccountsResponse>('/api/v1/auth/provider-accounts', {
        signal,
        decode: decodeMultiAccountProviderAccounts,
      }),
      { ttlMs: 20_000, topics: ['provider_accounts'], reason },
    ),
    loadIntegrations(reason),
  ])
}

const NO_ACCOUNTS: readonly MultiAccountProviderAccount[] = []
const NO_INTEGRATIONS: readonly MultiAccountIntegration[] = []

function accountsOf(obs: Observed<MultiAccountProviderAccountsResponse>): readonly MultiAccountProviderAccount[] {
  if (obs.kind !== 'value') return NO_ACCOUNTS
  if (Array.isArray(obs.data.provider_accounts)) return obs.data.provider_accounts
  if (Array.isArray(obs.data.accounts)) return obs.data.accounts
  return NO_ACCOUNTS
}

function integrationsOf(obs: Observed<MultiAccountIntegrationsResponse>): readonly MultiAccountIntegration[] {
  return obs.kind === 'value' && Array.isArray(obs.data.integrations) ? obs.data.integrations : NO_INTEGRATIONS
}

export interface ProviderAccountsRead {
  readonly accountsObs: Observed<MultiAccountProviderAccountsResponse>
  readonly integrationsObs: Observed<MultiAccountIntegrationsResponse>
  readonly accounts: readonly MultiAccountProviderAccount[]
  readonly integrations: readonly MultiAccountIntegration[]
}

export function useProviderAccountsRead(): ProviderAccountsRead {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const accountsObs = resourceCache.observe<MultiAccountProviderAccountsResponse>(PROVIDER_ACCOUNTS_KEY).value
  const integrationsObs = resourceCache.observe<MultiAccountIntegrationsResponse>(INTEGRATIONS_KEY).value

  useEffect(() => {
    void loadProviderAccounts('mount')
  }, [epoch, session.kind])
  useStreamRefresh(WATCHED_TOPICS, () => void loadProviderAccounts('sse'))

  return {
    accountsObs,
    integrationsObs,
    accounts: accountsOf(accountsObs),
    integrations: integrationsOf(integrationsObs),
  }
}
