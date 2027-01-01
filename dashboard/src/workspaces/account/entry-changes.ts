import { useCallback, useEffect, useRef, useState } from 'react'
import { authSession, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { classifyOutboxApiError } from '../../core/mutation-outbox'
import type { ApiError } from '../../core/transport'
import type { Result } from '../../lib/result'
import { useLatestRead, useOneWrite } from '../../lib/use-request'
import type { AllowlistEntry, InviteRecord, IssuedInvite, RegistrableIdentity } from './wire'

export function registeredFor(row: AllowlistEntry, who: RegistrableIdentity, set: string | null, actor: string) {
  const identity = row.identity
  return row.registrar === actor && row.status.kind === 'open' && (row.permissionSet?.id ?? null) === set
    && (who.provider === 'google'
      ? identity.provider === 'google' && who.sub === identity.sub
      : identity.provider === 'github' && who.userId === identity.userId)
}

export interface CheckedInvite extends IssuedInvite {
  readonly actor: string
  readonly set: string | null
}

export function stillOpen(row: InviteRecord, issued: CheckedInvite) {
  return row.id === issued.id && row.role === issued.role && row.status.kind === 'open'
    && row.issuer.kind === 'admin' && row.issuer.userId === issued.actor
    && row.expiresAtMs === issued.expiresAtMs && issued.expiresAtMs > Date.now()
    && (row.permissionSet?.id ?? null) === issued.set
}

// A new view must not start with the pre-write list when the previous
// one left before the server answered. Share only completion, never links.
const creating = new Map<string, Promise<void>>()

type Rows<T> = readonly T[] | null
type List<T> = (fetchImpl?: typeof fetch, signal?: AbortSignal) => Promise<Result<readonly T[], ApiError>>

/** Both tabs are keyed by the session epoch. A creation needs its new ID
 * and the matching grant from a fresh read. Other rows can end independently. */
export function useEntryChanges<T extends { readonly id: string }>(kind: 'invite' | 'allowlist', list: List<T>) {
  const epoch = sessionEpoch.value
  const key = `${epoch}:${kind}`
  const [rows, setRows] = useState<Rows<T>>(null)
  const [problem, setProblem] = useState<string | null>(null)
  const [unread, setUnread] = useState<string | null>(null)
  const { loading, run: read } = useLatestRead()
  const { running, run: write, drop } = useOneWrite<'create'>()
  const latest = useRef<Promise<Rows<T>> | null>(null)

  const reload = useCallback(() => {
    let observed: Rows<T> = null
    const request: Promise<Rows<T>> = read(async (signal, wanted) => {
      const previous = creating.get(key)
      if (previous) await previous
      if (!wanted()) return
      const res = await list(undefined, signal)
      if (!wanted()) return
      if (res.ok) {
        observed = res.value
        setRows(observed)
      }
      setUnread(res.ok ? null : res.error.message)
    }).then(() => latest.current === request ? observed : latest.current)
    // An observer refresh may supersede a read begun by the mutation.
    latest.current = request
    return request
  }, [key, list, read])

  useEffect(() => {
    drop()
    setRows(null)
    setUnread(null)
    setProblem(null)
    void reload()
  }, [drop, reload])
  useUnnamedReads(() => { void reload() })

  const blocked = rows === null || loading || unread !== null
  function create<R extends { readonly id: string }>(
    send: () => Promise<Result<R, ApiError>>,
    confirm: (reply: R, row: T, actor: string) => boolean,
    unknown: string,
  ) {
    const session = authSession.value
    if (blocked || !rows || session.kind !== 'signed_in' || !isEpochCurrent(epoch)) return
    return write('create', async wanted => {
      if (creating.has(key)) {
        await reload()
        return
      }
      setProblem(null)
      const request = send()
      const finish = () => { creating.delete(key) }
      creating.set(key, request.then(finish, finish))
      const res = await request
      if (!wanted()) return
      if (!res.ok && classifyOutboxApiError(res.error) === 'rejected') {
        setProblem(res.error.message)
        if (res.error.status === 409) await reload()
        return
      }
      const current = await reload()
      if (!wanted()) return
      if (res.ok && !rows.some(row => row.id === res.value.id)) {
        const row = current?.find(item => item.id === res.value.id)
        if (row && confirm(res.value, row, session.accountId)) return
      }
      setProblem(unknown)
    })
  }

  return {
    epoch, rows: rows ?? [], loading, loadedOnce: rows !== null, blocked, reload, create,
    submitting: running !== null, error: [problem, unread].filter(Boolean).join(' '), setError: setProblem,
  }
}
