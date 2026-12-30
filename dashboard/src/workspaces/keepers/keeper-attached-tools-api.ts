/** The tool providers a Keeper is signed in to. */

import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { decodeOAuthClientSetup } from '../../lib/oauth-client-setup'
import { decodeProviderApps, registrationClientNames } from '../../lib/oauth-provider-apps'
import type { Result } from '../../lib/result'
import { serviceCategoryOf } from '../../lib/service-category'
import { type ApiError, apiGet } from '../../core/transport'
import type { KeeperAttachedAccount, KeeperAttachedProvider, SharedLogin } from './types'
import { isRecord } from '../../lib/type-guards'
import { asNonEmptyString } from '../../lib/json-coerce'

export interface KeeperAttachedToolsSnapshot {
  readonly keeper?: string
  readonly providers: readonly KeeperAttachedProvider[]
  readonly callbackUrl: string | null
}

function unixSeconds(value: unknown): number | undefined {
  return typeof value === 'number' && value > 0 && Number.isFinite(new Date(value * 1000).getTime()) ? value : undefined
}

function decodeKeeperAttachedAccounts(raw: unknown): readonly KeeperAttachedAccount[] {
  if (!Array.isArray(raw)) return []
  return raw.filter(isRecord).flatMap((entry): KeeperAttachedAccount[] => {
    const account = asNonEmptyString(entry.account)
    if (!account) return []
    const problem = asNonEmptyString(entry.problem)
    const loginEndedAt = unixSeconds(entry.login_ended_at)
    if (problem) return [{ kind: 'unreadable', account, problem, loginEndedAt }]
    return typeof entry.tool_count === 'number' && Number.isInteger(entry.tool_count) && entry.tool_count >= 0
      ? [{ kind: 'held', account, toolCount: entry.tool_count, discoveredAt: unixSeconds(entry.discovered_at), loginEndedAt }]
      : [{ kind: 'unreadable', account, problem: '도구 수를 읽지 못했습니다.', loginEndedAt }]
  })
}

function decodeSharedLogins(raw: unknown): readonly SharedLogin[] {
  if (!Array.isArray(raw)) return []
  return raw.filter(isRecord).flatMap((entry): SharedLogin[] => {
    const account = asNonEmptyString(entry.account)
    if (!account) return []
    const loginEndedAt = unixSeconds(entry.login_ended_at)
    return Array.isArray(entry.keepers)
      ? [{ kind: 'known', account, loginEndedAt, keepers: entry.keepers.filter((x): x is string => typeof x === 'string') }]
      : [{ kind: 'unreadable', account, loginEndedAt, problem: asNonEmptyString(entry.problem) ?? '쓰는 Keeper를 읽지 못했습니다.' }]
  })
}

function decodeKeeperAttachedProviders(raw: unknown): readonly KeeperAttachedProvider[] {
  const list = isRecord(raw) && Array.isArray(raw.providers) ? raw.providers : []
  return list.filter(isRecord).map((p): KeeperAttachedProvider => {
    const cb = isRecord(p.callback) ? p.callback : null
    const accounts = decodeKeeperAttachedAccounts(p.accounts)
    const enabled = typeof p.enabled === 'boolean' ? p.enabled : undefined
    const switchProblem = asNonEmptyString(p.switch_problem)
      ?? (enabled === undefined && (p.attached === true || accounts.length > 0)
        ? '서비스가 켜져 있는지 확인할 수 없습니다.' : undefined)
    return {
      provider: asNonEmptyString(p.provider) ?? '',
      provider_label: asNonEmptyString(p.provider_label) ?? asNonEmptyString(p.provider) ?? '',
      keywords: Array.isArray(p.keywords)
        ? p.keywords.filter((x): x is string => typeof x === 'string')
        : undefined,
      category: serviceCategoryOf(p.category),
      attached: p.attached === true,
      enabled: switchProblem ? undefined : enabled,
      tools: Array.isArray(p.tools)
        ? p.tools.filter((x): x is string => typeof x === 'string')
        : undefined,
      accounts,
      accounts_problem: asNonEmptyString(p.accounts_problem) ?? undefined,
      problem: asNonEmptyString(p.problem) ?? undefined,
      switch_problem: switchProblem,
      callback_url: cb ? (asNonEmptyString(cb.url) ?? undefined) : undefined,
      callback_problem: cb ? (asNonEmptyString(cb.problem) ?? undefined) : undefined,
      mcp_url: asNonEmptyString(p.mcp_url) ?? undefined,
      client_setup: decodeOAuthClientSetup(p.client_setup),
      app_requirement: p.client_secret_required === true ? 'client_id_and_secret'
        : p.app_required === true ? 'client_id' : undefined,
      client_group: asNonEmptyString(p.client_group) ?? undefined,
      registration_client_names: registrationClientNames(p.registration_client_names),
      several_accounts: p.several_accounts === true,
      login_kept_here: p.login_kept_here === true,
      gh_hostname: asNonEmptyString(p.gh_hostname) ?? undefined,
      shared_logins: decodeSharedLogins(p.shared_logins),
      shared_logins_problem: asNonEmptyString(p.shared_logins_problem) ?? undefined,
      apps: decodeProviderApps(p.apps),
      apps_problem: asNonEmptyString(p.apps_problem) ?? undefined,
    }
  }).filter((p) => p.provider.length > 0)
}

export function fetchKeeperOAuthAttachedToolsApi(
  keeper: string,
  signal?: AbortSignal,
): Promise<Result<KeeperAttachedToolsSnapshot, ApiError>> {
  return apiGet<KeeperAttachedToolsSnapshot>(
    `/api/v1/keepers/oauth/attached-tools?keeper=${encodeURIComponent(keeper)}`,
    {
      signal,
      cache: 'no-store',
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      decode: (raw) => {
        const callback = isRecord(raw) && isRecord(raw.callback) ? raw.callback : null
        return {
          keeper: isRecord(raw) && typeof raw.keeper === 'string' ? raw.keeper : undefined,
          providers: decodeKeeperAttachedProviders(raw),
          callbackUrl: callback ? asNonEmptyString(callback.url) : null,
        }
      },
    },
  )
}
