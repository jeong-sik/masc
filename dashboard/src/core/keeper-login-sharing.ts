/**
 * One login of a service that several Keepers use: whom it can be given to, giving it, and deleting it.
 * Signing in for several Keepers at once is `startKeeperOAuthPopupFlow` with `shareWith`.
 */

import { apiGet, apiMutate, type ApiError } from './transport'
import { accountFields, markingIdentityChange, readLoginRevocation, type LoginRevocation } from './keeper-oauth-flow'
import { decodeSharedLoginChange, strings, type SharedLoginChange } from './shared-login-change'
import type { Result } from '../lib/result'
import { isRecord } from '../lib/type-guards'

/** What a Keeper holds under the login's name. `unknown`: the server could not read it, or said a word this does not know. */
export type HeldLogin = 'none' | 'its_own' | 'shared' | 'unknown'

export interface ShareChoice {
  readonly keeper: string
  readonly holds: HeldLogin
  /** Why `unknown`, in the server's words. */
  readonly problem?: string
}

function decodeShareChoices(raw: unknown): readonly ShareChoice[] {
  // An answer of another shape is no answer: read as an empty list, it would say that nobody can be added.
  if (!isRecord(raw) || !Array.isArray(raw.keepers)) throw new Error('서버 답에 Keeper 목록이 없음')
  return raw.keepers.map((row: unknown): ShareChoice => {
    if (!isRecord(row) || typeof row.keeper !== 'string' || !row.keeper) throw new Error('서버 답에 이름 없는 Keeper가 있음')
    return row.login === 'none' || row.login === 'its_own' || row.login === 'shared'
      ? { keeper: row.keeper, holds: row.login }
      : { keeper: row.keeper, holds: 'unknown', problem: typeof row.problem === 'string' ? row.problem : undefined }
  })
}

/** The Keepers a login of this name can be given to. Those the operator may not change are not in the answer. */
export function fetchShareChoices(
  provider: string,
  account: string,
  signal?: AbortSignal,
): Promise<Result<readonly ShareChoice[], ApiError>> {
  const query = new URLSearchParams({ provider, ...accountFields(account) })
  return apiGet<readonly ShareChoice[]>(`/api/v1/keepers/oauth/share-choices?${query.toString()}`, {
    signal,
    cache: 'no-store',
    decode: decodeShareChoices,
  })
}

/**
 * Lets [keepers] use a login that was made already; no login window opens. With [owner], that Keeper's own login
 * becomes the shared one. Without it they join the login that is shared under this name.
 */
export function shareKeeperLogin(params: {
  readonly provider: string
  readonly account: string
  readonly owner?: string
  readonly keepers: readonly string[]
}): Promise<Result<SharedLoginChange, ApiError>> {
  return apiMutate<unknown>('POST', '/api/v1/keepers/oauth/share', {
    provider: params.provider,
    ...accountFields(params.account),
    ...(params.owner === undefined ? {} : { keeper: params.owner }),
    keepers: params.keepers,
  })
    .then(markingIdentityChange)
    .then(res => res.ok ? { ok: true, value: decodeSharedLoginChange(res.value) } : res)
}

/** `stopped`: not every Keeper could be taken off, so the login is still there for the others and nothing was revoked. */
export type SharedLoginDeletion =
  | { readonly kind: 'deleted'; readonly revocation: LoginRevocation }
  | { readonly kind: 'stopped'; readonly why: string; readonly stillUsedBy: readonly string[] }

function decodeSharedLoginDeletion(raw: unknown): SharedLoginDeletion {
  return isRecord(raw) && typeof raw.stopped === 'string'
    ? { kind: 'stopped', why: raw.stopped, stillUsedBy: strings(raw.still_used_by) }
    : { kind: 'deleted', revocation: readLoginRevocation(raw) }
}

/** Takes every Keeper off a shared login and deletes it; the service is asked to revoke it only with [revoke]. */
export function deleteSharedLogin(
  provider: string,
  account: string,
  revoke: boolean,
): Promise<Result<SharedLoginDeletion, ApiError>> {
  return apiMutate<unknown>('POST', '/api/v1/keepers/oauth/logins/delete', {
    provider,
    ...accountFields(account),
    ...(revoke ? { revoke: true } : {}),
  })
    .then(markingIdentityChange)
    .then(res => res.ok ? { ok: true, value: decodeSharedLoginDeletion(res.value) } : res)
}
