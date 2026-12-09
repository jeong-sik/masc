/**
 * The two reads of Account → 제공자 계정: the person's provider accounts
 * (GET /api/v1/auth/provider-accounts) and what each provider takes
 * (GET /api/v1/auth/integrations). Both read again when the observer stream
 * names provider accounts or config, and after a reconnect or resync.
 */

import { useEffect, useRef } from 'react'
import {
  apiGet,
  authSession,
  canAccessMemberWorkspace,
  extractObserverTopics,
  isEpochCurrent,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  type Observed,
} from '../../core'
import {
  decodeMultiAccountIntegrations,
  decodeMultiAccountProviderAccounts,
  type MultiAccountIntegration,
  type MultiAccountIntegrationsResponse,
  type MultiAccountProviderAccount,
  type MultiAccountProviderAccountsResponse,
} from '../runtime/types'

export const PROVIDER_ACCOUNTS_KEY = 'account:provider-accounts'
/** Shared with Quotas, which names providers by it. */
export const INTEGRATIONS_KEY = 'runtime:auth-integrations'
const WATCHED_TOPICS: ReadonlySet<string> = new Set(['provider_accounts', 'config', 'dataset_invalidation'])
const SSE_REFRESH_DELAY_MS = 450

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
    resourceCache.fetch<MultiAccountIntegrationsResponse>(
      INTEGRATIONS_KEY,
      (signal) => apiGet<MultiAccountIntegrationsResponse>('/api/v1/auth/integrations', {
        signal,
        decode: decodeMultiAccountIntegrations,
      }),
      { ttlMs: 30_000, topics: ['provider_accounts', 'config'], reason },
    ),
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
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    void loadProviderAccounts('mount')
  }, [epoch, session.kind])

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null
    const recover = () => {
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      void loadProviderAccounts('sse')
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (!extractObserverTopics(frame).some((topic) => WATCHED_TOPICS.has(topic))) return
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => {
        timer = null
        recover()
      }, SSE_REFRESH_DELAY_MS)
    })
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [epoch])

  return {
    accountsObs,
    integrationsObs,
    accounts: accountsOf(accountsObs),
    integrations: integrationsOf(integrationsObs),
  }
}
