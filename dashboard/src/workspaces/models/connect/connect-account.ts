/** Connects an account, `POST /api/v1/runtime/models/accounts`. A pasted key is in the request and in nothing else here. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { apiMutate } from '../../../core/transport'
import type { BilingualCopy } from '../../../lib/copy'
import { isRecord } from '../../../lib/type-guards'
import type { Change } from '../changes'
import type { ModelSettings } from '../model-types'
import { readWarnings } from '../save'
import type { UndrawnAnswer } from '../save-line'
import { readConnectRefusals, type ConnectRefusal } from './connect-refusals'
import { isUnheard } from './unheard'

/** One way in. Nothing is sent for a server that asks for no key. */
export type WayIn =
  | { readonly own_login: true }
  | { readonly kept_login: string }
  /** A login that has just finished. */
  | { readonly login: string }
  | { readonly variable: string }
  | { readonly key: string }
  | Readonly<Record<string, never>>

/** The step that is put at the end of an order, for a service no order calls. */
export interface CallBody {
  readonly order: string
  readonly model: string
  readonly effort?: string
}

export type Connecting =
  | { readonly service: string; readonly with: WayIn; readonly call?: CallBody }
  /** A server of one's own has no service to name, and needs a name of its own. */
  | { readonly with: { readonly address: string; readonly key: string | null }; readonly label: string }

/** The settings say the rest of it once they are read again: what calls it, and whether it can be taken out. */
export interface Connected {
  readonly account: string
  readonly warnings: readonly BilingualCopy[]
}

function decodeConnected(raw: unknown): Connected {
  // One that was sent along with changes comes back in a list.
  const made: unknown = isRecord(raw) && Array.isArray(raw.accounts) ? raw.accounts[0] : raw
  const warnings = readWarnings(raw)
  if (warnings === null || !isRecord(made) || typeof made.account !== 'string') {
    throw new Error('the answer to a connection does not say what was connected')
  }
  return { account: made.account, warnings }
}

/**
 * The server asks an address for its models under two paths, 15 seconds each, before it says that nothing answers there.
 * Given up on earlier, a wrong address would look like a server of MASC that is gone.
 */
const ADDRESS_TIMEOUT_MS = 45_000

/** The `changes` are saved together with the connection, or neither is. */
export async function connectAccount(
  revision: string, connecting: Connecting, changes: readonly Change[],
): Promise<UndrawnAnswer<Connected, ConnectRefusal>> {
  const answer = await apiMutate(
    'POST',
    '/api/v1/runtime/models/accounts',
    { expected_revision: revision, ...(changes.length === 0 ? connecting : { accounts: [connecting], changes }) },
    { decode: decodeConnected, timeoutMs: 'service' in connecting ? DEFAULT_POST_TIMEOUT_MS : ADDRESS_TIMEOUT_MS },
  )
  if (answer.ok) return { kind: 'done', value: answer.value }
  const { kind, message, body } = answer.error
  switch (kind) {
    case 'conflict_cas':
      return { kind: 'moved_on' }
    case 'validation': {
      const refusals = readConnectRefusals(body, message)
      return refusals.length > 0 ? { kind: 'refused', refusals } : { kind: 'turned_down', message }
    }
    default:
      return isUnheard(answer.error) ? { kind: 'unheard', message: '' } : { kind: 'failed', message }
  }
}

/**
 * The account that may have been connected when the answer was lost: the one new account of the service since. Somebody
 * else can have connected it, so a person is asked whether it is theirs.
 */
export function newSince(before: ModelSettings, now: ModelSettings, connecting: Connecting): string | null {
  const known = new Set(before.services.flatMap(({ accounts }) => accounts.map(({ name }) => name)))
  const [made, ...others] = now.services.flatMap(({ name: service, accounts }) => accounts.filter(({ name, label }) =>
    !known.has(name) && ('service' in connecting ? service === connecting.service : label === connecting.label)))
  return made && others.length === 0 ? made.name : null
}
