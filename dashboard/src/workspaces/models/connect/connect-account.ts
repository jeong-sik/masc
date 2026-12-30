/** Connects an account, `POST /api/v1/runtime/models/accounts`. A pasted key is in the request and in nothing else here. */

import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { apiMutate } from '../../../core/transport'
import { resolveCopy, type BilingualCopy } from '../../../lib/copy'
import { isRecord, isStringArray } from '../../../lib/type-guards'
import { uuidV7 } from '../../../lib/uuid'
import type { Change } from '../changes'
import type { ModelSettings } from '../model-types'
import { readWarnings } from '../save'
import type { UndrawnAnswer } from '../save-line'
import { callersIn } from './connect-plan'
import { selectionOf } from './the-account-shown'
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

export interface Connected {
  readonly kind: 'saved'
  readonly revision: string
  readonly account: string
  readonly orders: readonly string[]
  readonly jobs: readonly string[]
  readonly seats: readonly string[]
  readonly warnings: readonly BilingualCopy[]
}

function names(value: unknown): value is readonly string[] {
  return isStringArray(value) && value.every(name => name !== '' && name === name.trim())
    && new Set(value).size === value.length
}

function decodeConnected(
  raw: unknown, status: number, connectionId: string, before: string, grouped: boolean,
): Connected {
  const warnings = readWarnings(raw)
  if (status !== 200 || !isRecord(raw) || raw.ok !== true || raw.connection_id !== connectionId
    || raw.expected_revision !== before || typeof raw.revision !== 'string' || !/^[0-9a-f]{64}$/.test(raw.revision)
    || raw.revision.length !== 64 || raw.revision === before || warnings === null || (raw.undo !== null && !Array.isArray(raw.undo))
    || Object.keys(raw).some(key => ![
      'ok', 'connection_id', 'expected_revision', 'revision', 'undo', 'keys_left', 'warnings',
      ...(grouped ? ['accounts'] : ['account', 'orders', 'jobs', 'seats']),
    ].includes(key))) {
    throw new Error('the server did not identify this connection')
  }
  // The direct route returns the account at top level. A combined edit must
  // produce exactly one account for the one we submitted, and no other one.
  const row: unknown = grouped
    ? Array.isArray(raw.accounts) && raw.accounts.length === 1 ? raw.accounts[0] : null
    : raw
  if (!isRecord(row) || typeof row.account !== 'string' || !row.account || row.account.trim() !== row.account
    || !names(row.orders) || !names(row.jobs) || !names(row.seats)
    || (grouped && (row.models !== null && !Array.isArray(row.models)
      || Object.keys(row).some(key => !['account', 'orders', 'jobs', 'seats', 'models'].includes(key))))) {
    throw new Error('the connection does not name one account and its callers')
  }
  return {
    kind: 'saved', account: row.account, revision: raw.revision, warnings,
    orders: row.orders, jobs: row.jobs, seats: row.seats,
  }
}

/** Check the committed file before using its new account for a paid request. */
export function confirmsConnection(
  before: ModelSettings | null, now: ModelSettings, connecting: Connecting, receipt: Connected,
): boolean {
  if (!before || before.revision === now.revision || now.revision !== receipt.revision
    || newSince(before, now, connecting) !== receipt.account || !selectionOf(now, receipt.account)) return false
  const callers = callersIn(now, receipt.account)
  const same = (sent: readonly string[], seen: readonly string[]) =>
    sent.length === seen.length && sent.every(name => seen.includes(name))
  return same(receipt.orders, callers.orders) && same(receipt.jobs, callers.jobs) && same(receipt.seats, callers.seats)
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
  let connectionId: string
  try {
    connectionId = uuidV7()
  } catch {
    return { kind: 'failed', message: resolveCopy({
      ko: '연결 요청 ID를 만들 수 없어 계정을 전송하지 않았습니다.',
      en: 'Could not create a request ID. The account was not sent.',
    }) }
  }
  const answer = await apiMutate(
    'POST',
    '/api/v1/runtime/models/accounts',
    { connection_id: connectionId, expected_revision: revision, ...(changes.length === 0 ? connecting : { accounts: [connecting], changes }) },
    {
      decode: (raw, status) => decodeConnected(raw, status, connectionId, revision, changes.length > 0),
      timeoutMs: 'service' in connecting ? DEFAULT_POST_TIMEOUT_MS : ADDRESS_TIMEOUT_MS,
    },
  )
  if (answer.ok) return { kind: 'done', value: answer.value }
  const { kind, message, body } = answer.error
  switch (kind) {
    case 'conflict_cas':
      // Only a conflict in the expected revision authorizes the save line
      // to prepare another connection from a newer file.
      return isRecord(body) && body.code === 'revision_conflict' && typeof body.error === 'string'
        && body.error.trim() !== '' && Object.keys(body).every(key => key === 'error' || key === 'code')
        ? { kind: 'moved_on' } : { kind: 'unheard', message: '' }
    case 'server':
      return { kind: 'unheard', message: '' }
    case 'validation': {
      if (!isRecord(body) || 'ok' in body || 'account' in body || 'accounts' in body || 'revision' in body) {
        return { kind: 'unheard', message: '' }
      }
      const refusals = readConnectRefusals(body, message)
      return refusals.length > 0 ? { kind: 'refused', refusals } : { kind: 'failed', message }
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
