// Connecting a subscription with an API key. The person gives a key of
// their own; the server records an account for it and stores the key in a
// file of that account (lib/server/server_key_account_registration.ml).
// Nothing of the key comes back in an answer. 계정 → 내 모델 계정 sends the
// key (provider-accounts-tab.ts) and reads the answer here. The request has no idempotency
// key: the same key sent twice makes two accounts.

import { isRecord } from '../../lib/type-guards'
import { isAuthzId } from './authz-id'

/** The route that registers a key (lib/server/server_login_http.ml). */
export const addPath = '/api/v1/setup/accounts/key'

/** The first status of an answer that is a failure, not a refusal: the
    server, or what stands in front of it, did not say that it did nothing. */
const serverFailure = 500

/** The codes of a key the server did not take, or took and could not keep
    (lib/server/server_key_account.ml, `register`). */
const refusalCodes = [
  'invalid_request', 'not_a_key', 'unknown_integration', 'integration_takes_no_key', 'registration_refused',
  'internal_error', 'configuration_unavailable', 'registration_not_recorded', 'key_not_stored', 'account_not_removed',
] as const

/** Why a key was not stored. A code this page does not know is kept apart,
    and so is an answer with none. */
export type AddRefusal = typeof refusalCodes[number] | 'unrecognised'

const text = (value: unknown): string | null => (typeof value === 'string' && value !== '' ? value : null)

/** What came of sending a key. */
export type Sent =
  /** The server recorded the account `accountId` and stored the key. */
  | { readonly kind: 'stored'; readonly accountId: string }
  | { readonly kind: 'signed_out' }
  /** `reason` is the server's own sentence. `accountId` is the account the
      server recorded and could not remove again (`account_not_removed`),
      else null. */
  | { readonly kind: 'refused'; readonly status: number; readonly code: AddRefusal; readonly reason: string | null; readonly accountId: string | null }
  /** No answer came: the server may have stored the key. */
  | { readonly kind: 'unreachable' }
  /** An answer came as if all was well, and it names no key account: it is
      not the answer of this route. */
  | { readonly kind: 'unreadable' }
  /** A failure with no code of this route. It is not the server's word that
      it stored nothing: what stands in front of the server answers so too,
      after the server stored the key. */
  | { readonly kind: 'server_failed' }

/** The account a body says the key was stored for
    (lib/server/server_key_account.ml, `register`), or null. */
function storedFor(json: unknown): string | null {
  if (!isRecord(json) || json.kind !== 'key' || Object.keys(json).length !== 2) return null
  const id = json.provider_account_id
  return isAuthzId(id) ? id : null
}

/** Reads the answer of the route, given its status and its body (undefined
    when the body was not JSON). */
export function readKeyAddAnswer(status: number, json: unknown): Sent {
  if (status === 401) return { kind: 'signed_out' }
  if (status >= 200 && status < 300) {
    const accountId = status === 200 ? storedFor(json) : null
    return accountId === null ? { kind: 'unreadable' } : { kind: 'stored', accountId }
  }
  const code = isRecord(json) ? json.code : undefined
  const known = refusalCodes.find((one) => one === code)
  if (known === undefined && status >= serverFailure) return { kind: 'server_failed' }
  return {
    kind: 'refused',
    status,
    code: known ?? 'unrecognised',
    reason: isRecord(json) ? text(json.error) : null,
    accountId: isRecord(json) ? text(json.provider_account_id) : null,
  }
}

/** Whether a refused add can have changed what the page reads: the server
    recorded an account it could not remove again, or the page offered a
    subscription the server does not take a key for. */
export function keyAddRefusalNeedsRefresh(code: AddRefusal): boolean {
  switch (code) {
    case 'account_not_removed':
    case 'unknown_integration':
    case 'integration_takes_no_key':
      return true
    case 'invalid_request':
    case 'not_a_key':
    case 'registration_refused':
    case 'internal_error':
    case 'configuration_unavailable':
    case 'registration_not_recorded':
    case 'key_not_stored':
    case 'unrecognised':
      return false
  }
}
