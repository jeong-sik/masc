/** Removes a login no account uses: `POST /api/v1/runtime/models/logins/remove`. There is no way back, so ask first. */

import { signal } from '@preact/signals-react'
import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { sessionEpoch } from '../../../core/auth'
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

type KeptFolder = { readonly service: string; readonly id: string }
type PendingRemoval = { readonly state: 'removing' | 'needs_read' }
const keyOf = (service: string, id: string) => JSON.stringify([service, id])

export function createLoginRemovalGuard() {
  const pending = signal<ReadonlyMap<string, PendingRemoval>>(new Map())
  return {
    status(service: string, id: string) {
      return pending.value.get(keyOf(service, id))?.state
    },
    begin(service: string, id: string) {
      const key = keyOf(service, id)
      if (pending.peek().has(key)) return null
      pending.value = new Map(pending.peek()).set(key, { state: 'removing' })
      return (needsRead: boolean) => {
        const next = new Map(pending.peek())
        if (needsRead) next.set(key, { state: 'needs_read' })
        else next.delete(key)
        pending.value = next
      }
    },
    /** Only an eligible folder in a read started after the reply clears its block. */
    confirmAfterRead() {
      const started = pending.peek()
      return (folders: readonly KeptFolder[]) => {
        const current = pending.peek()
        const keys = folders.map(({ service, id }) => keyOf(service, id)).filter(key => {
          const entry = current.get(key)
          return entry?.state === 'needs_read' && entry === started.get(key)
        })
        if (keys.length === 0) return
        const next = new Map(current)
        for (const key of keys) next.delete(key)
        pending.value = next
      }
    },
  }
}

export type LoginRemovalGuard = ReturnType<typeof createLoginRemovalGuard>

let currentGuard: { readonly epoch: number; readonly guard: LoginRemovalGuard } | undefined

/** Both lists and subsequent windows share the guard until the authentication epoch changes. */
export function loginRemovalForSession(): LoginRemovalGuard {
  const epoch = sessionEpoch.peek()
  if (currentGuard?.epoch !== epoch) currentGuard = { epoch, guard: createLoginRemovalGuard() }
  return currentGuard.guard
}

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
