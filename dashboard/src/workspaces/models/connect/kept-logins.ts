/** Removes a login no account uses: `POST /api/v1/runtime/models/logins/remove`. There is no way back, so ask first. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { apiMutate } from '../../../core/transport'
import { isRecord } from '../../../lib/type-guards'
import { isUnheard } from './unheard'

export type RemovedAnswer =
  /** The server confirmed removal of this login folder. */
  | { readonly kind: 'removed' }
  /** An account took it meanwhile, or something is running on it. The list is read again here as well. */
  | { readonly kind: 'in_use'; readonly message: string }
  | { readonly kind: 'failed'; readonly message: string }
  /** No answer came. It may be gone. */
  | { readonly kind: 'unheard' }

export async function removeKeptLogin(service: string, id: string): Promise<RemovedAnswer> {
  const answer = await apiMutate<boolean>(
    'POST',
    '/api/v1/runtime/models/logins/remove',
    { service, kept_login: id },
    {
      timeoutMs: DEFAULT_POST_TIMEOUT_MS,
      decode: (value, status) => status === 200 && isRecord(value)
        && value.ok === true && value.removed === 'account_home'
        && value.service === service && value.kept_login === id
        && Object.keys(value).length === 4,
    },
  )
  if (answer.ok) return answer.value ? { kind: 'removed' } : { kind: 'unheard' }
  const { kind, message, status } = answer.error
  // A partial cleanup or an unreadable folder can also produce these statuses.
  if (status !== null && status >= 500) return { kind: 'unheard' }
  switch (kind) {
    case 'not_found':
      return { kind: 'unheard' }
    case 'conflict_cas':
      return { kind: 'in_use', message }
    default:
      return isUnheard(answer.error) ? { kind: 'unheard' } : { kind: 'failed', message }
  }
}
