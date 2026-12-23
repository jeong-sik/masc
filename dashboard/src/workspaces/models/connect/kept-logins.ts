/** Removes a login no account uses: `POST /api/v1/runtime/models/logins/remove`. There is no way back, so ask first. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { apiMutate, type ApiError } from '../../../core/transport'
import { isRecord } from '../../../lib/type-guards'

export type RemovedAnswer =
  /** The list is read again after either of these. */
  | { readonly kind: 'removed' }
  | { readonly kind: 'not_there' }
  /** An account took it meanwhile, or something is running on it. The list is read again here as well. */
  | { readonly kind: 'in_use'; readonly message: string }
  | { readonly kind: 'failed'; readonly message: string }
  /** No answer came. It may be gone. */
  | { readonly kind: 'unheard' }

/** Something on the way, such as a proxy, answers for a server that is gone, but gives no reason of ours. */
const isUnheard = ({ kind, body }: ApiError): boolean => kind === 'network' || kind === 'timeout' || (kind === 'server' && !isRecord(body))

export async function removeKeptLogin(service: string, id: string): Promise<RemovedAnswer> {
  const answer = await apiMutate(
    'POST',
    '/api/v1/runtime/models/logins/remove',
    { service, kept_login: id },
    { timeoutMs: DEFAULT_POST_TIMEOUT_MS },
  )
  if (answer.ok) return { kind: 'removed' }
  const { kind, message } = answer.error
  switch (kind) {
    case 'not_found':
      return { kind: 'not_there' }
    case 'conflict_cas':
      return { kind: 'in_use', message }
    default:
      return isUnheard(answer.error) ? { kind: 'unheard' } : { kind: 'failed', message }
  }
}
