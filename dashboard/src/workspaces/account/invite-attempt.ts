import { signal } from '@preact/signals-react'
import { authSession, sessionEpoch, workspacePrefix } from '../../core/auth'
import { classifyOutboxApiError } from '../../core/mutation-outbox'
import { isRecord } from '../../lib/type-guards'
import { isCanonicalUuidV7 } from '../../lib/uuid'
import { isAuthzId } from './authz-id'
import { issueInvite, type InviteGift } from './wire'

/** Only the public address and the requested grant may outlive the form.
 * No link, token, or response goes into this record. */
export interface Attempt {
  readonly id: string
  readonly gift: InviteGift
}

const pending = signal<{ key: string; attempt: Attempt } | null>(null)
sessionEpoch.subscribe(() => { pending.value = null })

function storageKey() {
  const user = authSession.peek()
  if (user.kind !== 'signed_in') return null
  return 'masc.invite.pending:' + JSON.stringify([
    user.accountId, user.role, user.workspaceId, user.reportedWorkspaceId, workspacePrefix(),
  ])
}

function restored(key: string): Attempt | null {
  try {
    const raw: unknown = JSON.parse(sessionStorage.getItem(key) ?? 'null')
    if (!isRecord(raw) || !isCanonicalUuidV7(raw.id) || !isRecord(raw.gift)) return null
    const { role, permissionSetId } = raw.gift
    if (role === 'admin') return { id: raw.id, gift: { role } }
    if (role === 'member' && (permissionSetId === null || isAuthzId(permissionSetId))) {
      return { id: raw.id, gift: { role, permissionSetId } }
    }
  } catch { /* This browser may only permit in-memory recovery. */ }
  return null
}

export function pendingIssue(): Attempt | null {
  const key = storageKey()
  const live = pending.value
  if (!key) return null
  return live?.key === key ? live.attempt : restored(key)
}

export function finishIssue(id: string) {
  const key = storageKey()
  if (!key || pendingIssue()?.id !== id) return
  try { sessionStorage.removeItem(key) } catch { /* Memory is still available. */ }
  pending.value = null
}

export async function sendIssue(attempt: Attempt) {
  const key = storageKey()
  if (!key) throw new Error('로그인이 필요합니다.')
  const retry = pendingIssue() !== null
  const entry = { key, attempt }
  pending.value = entry
  try { sessionStorage.setItem(key, JSON.stringify(attempt)) } catch { /* Keep the in-memory lock. */ }
  const res = await issueInvite(attempt.gift, attempt.id)
  // A rejected retry says nothing about the earlier, timed-out request.
  if (pending.peek() === entry && !retry && !res.ok && res.error.status !== 409
    && classifyOutboxApiError(res.error) === 'rejected') finishIssue(attempt.id)
  return res
}
