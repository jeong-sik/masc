/**
 * Adding a Codex or Claude Code account after its login: the catalog models
 * are read once the login completes, the operator picks some, and
 * /api/v1/setup/host-accounts/add declares the account in runtime.toml. A
 * sign-out or account switch drops what was shown.
 */

import { useEffect, useRef, useState } from 'react'
import { authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core'
import { addHostAccount, loadHostAccountModels } from '../../api/host-account-add'
import { pushShellToast } from '../../shell/shell-state'
import type { SetupIntegration } from '../runtime/types'
import type { AccountAddition, AccountModels } from './host-account-models'

/** The protocols of a client that keeps its sign-in in an account home. */
const ACCOUNT_HOME_PROTOCOLS: ReadonlySet<string> = new Set(['claude-code', 'codex-app-server'])

/** A client row of the inventory that no provider declares: its login makes
 *  a new Codex or Claude Code account, which the operator then adds. */
export function addsAccount(row: SetupIntegration): boolean {
  return row.origin === 'masc_integration'
    && typeof row.protocol === 'string' && ACCOUNT_HOME_PROTOCOLS.has(row.protocol)
}

function toggled(set: ReadonlySet<string>, id: string): ReadonlySet<string> {
  const next = new Set(set)
  if (next.has(id)) next.delete(id)
  else next.add(id)
  return next
}

export interface AccountAdditionFlow {
  readonly value: AccountAddition | null
  /** The login of [row] signed in as [loginId]: offer the row's models. A
   *  second offer of the same login keeps what the operator chose. */
  readonly offer: (row: SetupIntegration, loginId: string) => Promise<void>
  /** Read the catalog again after a failed read, for the same login. */
  readonly retry: () => Promise<void>
  readonly toggle: (modelId: string) => void
  readonly close: () => void
  readonly add: () => Promise<void>
}

export interface AccountAdditionOptions {
  readonly onFailure: (text: string) => void
  readonly onClearFailure: () => void
  /** runtime.toml changed, or may have: the surface reads it again. */
  readonly onChanged: () => void
}

export function useAccountAddition(options: AccountAdditionOptions): AccountAdditionFlow {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const [value, setValue] = useState<AccountAddition | null>(null)
  const mountedRef = useRef(true)
  const modelsAbortRef = useRef<AbortController | null>(null)
  const optionsRef = useRef(options)
  optionsRef.current = options

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      modelsAbortRef.current?.abort()
    }
  }, [])

  useEffect(() => {
    modelsAbortRef.current?.abort()
    setValue(null)
  }, [epoch, session.kind])

  // A failed read keeps the login: the account is signed in, and a new
  // login would leave this one's account folder unused.
  const readModels = async (integrationId: string, loginId: string) => {
    modelsAbortRef.current?.abort()
    const ctrl = new AbortController()
    modelsAbortRef.current = ctrl
    const readEpoch = currentSessionEpoch()
    const res = await loadHostAccountModels(integrationId, ctrl.signal)
    if (!mountedRef.current || !isEpochCurrent(readEpoch) || ctrl.signal.aborted) return
    const models: AccountModels = res.ok
      ? { kind: 'read', models: res.value }
      : { kind: 'failed', message: res.error.message }
    setValue((cur) => (cur?.loginId === loginId ? { ...cur, models } : cur))
  }

  const offer = async (row: SetupIntegration, loginId: string) => {
    if (value?.loginId === loginId) return
    setValue({ integrationId: row.id, displayName: row.display_name, loginId, models: { kind: 'reading' }, chosen: new Set(), saving: false })
    await readModels(row.id, loginId)
  }

  const retry = async () => {
    const current = value
    if (current === null || current.models.kind !== 'failed') return
    setValue({ ...current, models: { kind: 'reading' } })
    await readModels(current.integrationId, current.loginId)
  }

  const toggle = (modelId: string) => {
    setValue((cur) => (cur !== null && !cur.saving ? { ...cur, chosen: toggled(cur.chosen, modelId) } : cur))
  }

  const close = () => {
    modelsAbortRef.current?.abort()
    setValue((cur) => (cur?.saving ? cur : null))
  }

  const add = async () => {
    const current = value
    if (current === null || current.saving || current.models.kind !== 'read' || current.chosen.size === 0) return
    if (!canAccessAdmin(authSession.peek())) return
    const startEpoch = currentSessionEpoch()
    // Catalog order: the first is the provider's wizard default.
    const models = current.models.models.map((model) => model.id).filter((id) => current.chosen.has(id))
    setValue({ ...current, saving: true })
    optionsRef.current.onClearFailure()
    const res = await addHostAccount(current.loginId, models)
    if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
    if (!res.ok) {
      setValue((cur) => (cur?.loginId === current.loginId ? { ...cur, saving: false } : cur))
      optionsRef.current.onFailure(res.outcomeUncertain
        ? '계정이 추가됐는지 확인하지 못했습니다. 다시 추가하기 전에 목록을 확인하세요.'
        : `계정 추가 실패: ${res.error.message}`)
      if (res.outcomeUncertain) optionsRef.current.onChanged()
      return
    }
    setValue((cur) => (cur?.loginId === current.loginId ? null : cur))
    pushShellToast(`${res.value.providerId} 계정을 추가했습니다. 모델 ${res.value.runtimeIds.length}개`, 'success')
    optionsRef.current.onChanged()
  }

  return { value, offer, retry, toggle, close, add }
}
