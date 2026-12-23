/**
 * The operator's Codex and Claude Code account folders that runtime.toml does
 * not declare (GET /api/v1/setup/host-accounts/unused): asking their client
 * whether an account is signed in there (/check), adding one with the models
 * chosen (/add), and removing one from disk (/remove).
 */

import { apiGet, apiMutate } from '../core/transport'
import { asString, isRecord } from '../components/common/normalize'
import { postAccountAddition } from './host-account-add'
import { parseAccountUnreadCause, type AccountLine } from '../workspaces/runtime/types'

/** The folder under official-clients the client keeps its accounts in. */
export type UnusedHomeClient = 'codex' | 'claude'

export interface UnusedAccountHome {
  readonly client: UnusedHomeClient
  readonly accountId: string
  readonly modifiedAt: string
  /** The setup inventory row whose models the folder is added with; null
   *  when the inventory has no row of the client. */
  readonly integrationId: string | null
  /** What the folder's login file names, read without starting the client. */
  readonly account: AccountLine
}

const UNUSED_PATH = '/api/v1/setup/host-accounts/unused'

function decodeClient(raw: unknown): UnusedHomeClient {
  if (raw === 'codex' || raw === 'claude') return raw
  throw new Error('Expected the client codex or claude')
}

function decodeAccount(raw: unknown): AccountLine {
  if (isRecord(raw) && raw.state === 'read') {
    const email = asString(raw.email)
    if (email === undefined || email === '' || !Array.isArray(raw.plan) || !raw.plan.every((label) => typeof label === 'string')) {
      throw new Error('Expected the email and plan the login file names')
    }
    return { state: 'read', email, plan: raw.plan }
  }
  if (isRecord(raw) && raw.state === 'not_read') {
    const spelled = asString(raw.cause)
    const cause = spelled === undefined ? null : parseAccountUnreadCause(spelled)
    if (cause === null) throw new Error('Expected why the login file was not read')
    return { state: 'not_read', cause }
  }
  throw new Error('Expected the account line of the folder')
}

function decodeHome(row: unknown): UnusedAccountHome {
  if (!isRecord(row)) throw new Error('Expected an account folder')
  const accountId = asString(row.account_id)
  const modifiedAt = asString(row.modified_at)
  if (accountId === undefined || modifiedAt === undefined) throw new Error('Expected an account id and its time')
  const integrationId = row.integration_id === null ? null : asString(row.integration_id)
  if (integrationId === undefined) throw new Error('Expected the row of the account folder or null')
  return { client: decodeClient(row.client), accountId, modifiedAt, integrationId, account: decodeAccount(row.account) }
}

function decodeHomes(raw: unknown): readonly UnusedAccountHome[] {
  if (!isRecord(raw) || !Array.isArray(raw.accounts)) throw new Error('Expected the unused account folders')
  return raw.accounts.map(decodeHome)
}

function decodeChecked(raw: unknown): boolean {
  if (!isRecord(raw) || typeof raw.authenticated !== 'boolean') throw new Error('Expected whether an account is signed in')
  return raw.authenticated
}

function decodeRemoved(raw: unknown): true {
  if (!isRecord(raw) || raw.ok !== true) throw new Error('Expected a removal receipt')
  return true
}

function homeBody(home: UnusedAccountHome) {
  return { client: home.client, account_id: home.accountId }
}

export function loadUnusedAccountHomes(signal?: AbortSignal) {
  return apiGet<readonly UnusedAccountHome[]>(UNUSED_PATH, { decode: decodeHomes, signal, cache: 'no-store' })
}

export function checkUnusedAccountHome(home: UnusedAccountHome) {
  return apiMutate<boolean>('POST', `${UNUSED_PATH}/check`, homeBody(home), { decode: decodeChecked })
}

export function addUnusedAccountHome(home: UnusedAccountHome, models: readonly string[]) {
  return postAccountAddition(`${UNUSED_PATH}/add`, { ...homeBody(home), models })
}

export function removeUnusedAccountHome(home: UnusedAccountHome) {
  return apiMutate<true>('POST', `${UNUSED_PATH}/remove`, homeBody(home), { decode: decodeRemoved })
}
