/**
 * The two reads of 계정 → 내 모델 계정: the person's accounts
 * (`Query.providerAccounts`) and what each provider takes
 * (`Query.personIntegrations`). Both read again when the observer stream
 * names provider accounts or config, and after a reconnect or resync.
 */

import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import type {
  ProviderAccountsReadQuery,
  ProviderAccountsReadQuery$data,
} from '../../__generated__/ProviderAccountsReadQuery.graphql'
import {
  authSession,
  canAccessMemberWorkspace,
  resourceCache,
  sessionEpoch,
  type Observed,
} from '../../core'
import { noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { fetchRelayQuery } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import { isNonBlank } from '../../lib/type-guards'
import { isAuthzId } from './authz-id'
import { INTEGRATIONS_KEY, loadIntegrations } from '../provider-credentials/integrations-read'
import { useFollowedReads } from '../../core/followed-reads'
import type {
  MultiAccountIntegration,
  MultiAccountIntegrationsResponse,
  MultiAccountProviderAccount,
  MultiAccountProviderAccountsResponse,
} from '../runtime/types'
import { decodeFailed } from '../../core/transport'

export const PROVIDER_ACCOUNTS_KEY = 'account:provider-accounts'
/** The list of provider accounts, read again when a notice names it (RFC a-notice-names-the-read-that-changed §3.7). */
export const PROVIDER_ACCOUNTS_READS: readonly ServerRead[] = ['provider_accounts']
const PROVIDER_ACCOUNTS_NOTICES = noticeNamesFor(PROVIDER_ACCOUNTS_READS)

const providerAccountsReadQuery = graphql`
  query ProviderAccountsReadQuery {
    providerAccounts {
      accounts {
        providerAccountId
        integrationId
        kind
        blocked
      }
      runtimes {
        runtimeId
        providerAccountId
      }
    }
  }
`

type RelayProviderAccountsPayload = ProviderAccountsReadQuery$data['providerAccounts']
type RelayAccountKind = RelayProviderAccountsPayload['accounts'][number]['kind']
type RelayAccountBlocked = NonNullable<RelayProviderAccountsPayload['accounts'][number]['blocked']>

function mapAccountKind(
  kind: RelayAccountKind,
): Result<{ readonly kind: 'login' } | { readonly kind: 'key'; readonly key: string }, string> {
  switch (kind) {
    case 'LOGIN':
      return ok({ kind: 'login' })
    case 'KEY_READABLE':
      return ok({ kind: 'key', key: 'readable' })
    case 'KEY_MISSING':
      return ok({ kind: 'key', key: 'key_missing' })
    case 'KEY_UNREADABLE':
      return ok({ kind: 'key', key: 'key_unreadable' })
    case 'KEY_NOT_LOOKED_AT':
      return ok({ kind: 'key', key: 'not_looked_at' })
    default: {
      const _: '%future added value' = kind
      return err(`providerAccounts: 알 수 없는 ProviderAccountKind (${String(_)})`)
    }
  }
}

function mapAccountBlocked(
  blocked: RelayAccountBlocked | null | undefined,
): Result<{ readonly removal?: string; readonly replacement?: string }, string> {
  if (blocked == null) return ok({})
  switch (blocked) {
    case 'REMOVAL_START_GIVEN_UP':
      return ok({ removal: 'start_given_up' })
    case 'REMOVAL_KEY_NOT_REMOVED':
      return ok({ removal: 'key_not_removed' })
    case 'REMOVAL_HOME_NOT_REMOVED':
      return ok({ removal: 'home_not_removed' })
    case 'REPLACEMENT_START_GIVEN_UP':
      return ok({ replacement: 'start_given_up' })
    default: {
      const _: '%future added value' = blocked
      return err(`providerAccounts: 알 수 없는 ProviderAccountBlocked (${String(_)})`)
    }
  }
}

export function decodeRelayProviderAccounts(
  raw: RelayProviderAccountsPayload,
): Result<MultiAccountProviderAccountsResponse, string> {
  if (typeof raw !== 'object' || raw === null || !Array.isArray(raw.accounts) || !Array.isArray(raw.runtimes)) {
    return err('providerAccounts: accounts 또는 runtimes 목록을 확인할 수 없습니다.')
  }
  const provider_accounts: MultiAccountProviderAccount[] = []
  const integrationByAccount = new Map<string, string>()
  for (let i = 0; i < raw.accounts.length; i += 1) {
    const acc = raw.accounts[i]
    if (typeof acc !== 'object' || acc === null) {
      return err(`providerAccounts.accounts[${i}]: 계정 항목이 객체가 아닙니다.`)
    }
    if (!isAuthzId(acc.providerAccountId)
        || !isNonBlank(acc.integrationId) || acc.integrationId !== acc.integrationId.trim()) {
      return err(`providerAccounts.accounts[${i}]: 계정 또는 서비스 식별자를 확인할 수 없습니다.`)
    }
    if (integrationByAccount.has(acc.providerAccountId)) {
      return err(`providerAccounts.accounts[${i}]: 계정 식별자가 중복됐습니다.`)
    }
    const kind = mapAccountKind(acc.kind)
    if (!kind.ok) return kind
    const blocked = mapAccountBlocked(acc.blocked)
    if (!blocked.ok) return blocked
    integrationByAccount.set(acc.providerAccountId, acc.integrationId)
    provider_accounts.push({
      provider_account_id: acc.providerAccountId,
      integration_id: acc.integrationId,
      ...kind.value,
      ...blocked.value,
    })
  }
  const runtimes: { readonly runtime_id: string; readonly provider_account_id: string; readonly integration_id?: string }[] = []
  for (let i = 0; i < raw.runtimes.length; i += 1) {
    const rt = raw.runtimes[i]
    if (typeof rt !== 'object' || rt === null) {
      return err(`providerAccounts.runtimes[${i}]: 런타임 항목이 객체가 아닙니다.`)
    }
    if (typeof rt.runtimeId !== 'string' || typeof rt.providerAccountId !== 'string') {
      return err(`providerAccounts.runtimes[${i}]: runtimeId 또는 providerAccountId가 문자열이 아닙니다.`)
    }
    const integrationId = integrationByAccount.get(rt.providerAccountId)
    runtimes.push({
      runtime_id: rt.runtimeId,
      provider_account_id: rt.providerAccountId,
      ...(integrationId !== undefined ? { integration_id: integrationId } : {}),
    })
  }
  return ok({ provider_accounts, runtimes })
}

export function loadProviderAccounts(reason: 'mount' | 'sse' | 'manual'): Promise<unknown> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()
  return Promise.all([
    resourceCache.fetch<MultiAccountProviderAccountsResponse>(
      PROVIDER_ACCOUNTS_KEY,
      async (signal) => {
        const res = await fetchRelayQuery<ProviderAccountsReadQuery>(providerAccountsReadQuery, {}, { signal })
        if (!res.ok) return res
        const decoded = decodeRelayProviderAccounts(res.value.providerAccounts)
        return decoded.ok ? decoded : err(decodeFailed(decoded.error))
      },
      { ttlMs: 20_000, topics: PROVIDER_ACCOUNTS_NOTICES, reason },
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
  useFollowedReads(PROVIDER_ACCOUNTS_READS, () => {
    // A name this build does not have marks no cached answer, so the entry is marked here.
    resourceCache.invalidateKey(PROVIDER_ACCOUNTS_KEY)
    void loadProviderAccounts('sse')
  })

  return {
    accountsObs,
    integrationsObs,
    accounts: accountsOf(accountsObs),
    integrations: integrationsOf(integrationsObs),
  }
}
