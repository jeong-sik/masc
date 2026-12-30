/** The environment variables a Keeper's commands get: the names that are saved, each with its own delete, and one form that saves another. */

import { useEffect, useRef, useState, type KeyboardEvent, type SyntheticEvent } from 'react'
import { ConfirmButton } from '../../components/primitives/confirm-button'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { isMoot } from '../../core/transport'
import { html } from '../../lib/html'
import { isSubmitEnter } from '../../lib/keyboard'
import { readFailureMessage } from '../../lib/read-failure'
import { pushShellToast } from '../../shell/shell-state'
import {
  fetchKeeperSecretsApi,
  mutateKeeperSecretApi,
  type SavedSecret,
  type SavedSecrets,
  type SecretScope,
} from './keeper-secrets-api'

const SCOPE_NAME: Readonly<Record<SecretScope, string>> = { keeper: '이 Keeper만', shared: '모든 Keeper' }

/** A saved value is never shown again. */
const LOST: Readonly<Record<SecretScope, string>> = {
  keeper: '지운 값은 되찾을 수 없습니다.',
  shared: '모든 Keeper에서 지웁니다. 지운 값은 되찾을 수 없습니다.',
}

/** By Keeper, the change that has no answer yet. The card goes with its tab, and the next one waits for the change. */
const underWay = new Map<string, { readonly key: string; readonly answered: Promise<unknown> }>()

sessionEpoch.subscribe(() => underWay.clear())

const rowKey = ({ scope, name, source }: SavedSecret): string => `${source}:${scope}:${name}`

export function KeeperSecretsCard({ keeperName, mayChange }: {
  readonly keeperName: string
  /** Asks the session again at the press: it can change while the card is open. */
  readonly mayChange: () => boolean
}) {
  const epoch = sessionEpoch.value
  const [saved, setSaved] = useState<SavedSecrets | null>(null)
  const [readError, setReadError] = useState<string | null>(null)
  /** The server keeps no secret for a Keeper that never ran: it answers 404 to the read and to a save. It answers the
   *  same for a Keeper whose saved record has an older format, which its next start writes anew. */
  const [neverRan, setNeverRan] = useState(false)
  const [name, setName] = useState('')
  const [value, setValue] = useState('')
  const [scope, setScope] = useState<SecretScope>('keeper')
  /** The row being deleted, or `save` for the form. */
  const [busy, setBusy] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)
  const nameRef = useRef<HTMLInputElement | null>(null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    const startEpoch = currentSessionEpoch()
    const ctrl = new AbortController()
    const before = underWay.get(keeperName)
    setSaved(null)
    setReadError(null)
    setNeverRan(false)
    setError(null)
    setName('')
    setValue('')
    setScope('keeper')
    setBusy(before ? before.key : null)
    // A read that overtakes the change lists the names from before it.
    const run = async () => {
      if (before) {
        await before.answered
        if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      }
      const res = await fetchKeeperSecretsApi(keeperName, ctrl.signal)
      if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (before) setBusy(null)
      if (res.ok) setSaved(res.value)
      else if (res.error.status === 404) setNeverRan(true)
      else if (res.error.kind !== 'aborted' && res.error.kind !== 'epoch_stale') setReadError(readFailureMessage(res.error))
    }
    void run()
    return () => {
      mountedRef.current = false
      ctrl.abort()
    }
  }, [keeperName, epoch])

  const send = async (key: string, payload: Parameters<typeof mutateKeeperSecretApi>[1]): Promise<boolean> => {
    const startEpoch = currentSessionEpoch()
    setBusy(key)
    setError(null)
    const change = { key, answered: mutateKeeperSecretApi(keeperName, payload) }
    underWay.set(keeperName, change)
    try {
      const res = await change.answered
      if (!isEpochCurrent(startEpoch) || !mayChange()) return false
      if (!mountedRef.current) {
        // The person went to another tab, and the line that says it went with the card.
        if (!res.ok && !isMoot(res.error)) {
          pushShellToast(`${keeperName} 시크릿 ${payload.name} ${payload.action === 'set_env' ? '저장' : '삭제'} 실패: ${res.error.message}`, 'error')
        }
        return false
      }
      if (!res.ok) {
        setError(`${payload.name}: ${res.error.message}`)
        return false
      }
      setSaved(res.value)
      setReadError(null)
      return true
    } finally {
      if (underWay.get(keeperName) === change) underWay.delete(keeperName)
      if (mountedRef.current && isEpochCurrent(startEpoch)) setBusy(null)
    }
  }

  const save = async () => {
    if (busy !== null || !mayChange()) return
    const trimmed = name.trim()
    if (trimmed === '' || value === '') {
      setError('환경변수 이름과 값을 입력하세요.')
      return
    }
    if (!await send('save', { action: 'set_env', scope, name: trimmed, value })) return
    setName('')
    setValue('')
  }

  const remove = async (secret: SavedSecret) => {
    if (busy !== null || !mayChange()) return
    if (await send(rowKey(secret), { action: 'delete_env', scope: secret.scope, name: secret.name })) nameRef.current?.focus()
  }

  if (neverRan) {
    return html`
      <div className="kp-card-head"><h3>시크릿</h3></div>
      <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-secrets-never-ran">이 Keeper에게 줄 키와 비밀번호를 환경변수로 저장하는 곳입니다. 위의 「켜기」로 한 번 켜면 여기에 넣을 칸이 나옵니다.</p>
    `
  }

  return html`
    <div className="kp-card-head"><h3>시크릿</h3></div>
    <p className="kp-roster-sub kp-wrap-text">환경변수로 넣어 줍니다. 저장한 값은 다시 표시되지 않습니다.</p>
    ${readError !== null && html`<div className="ap-error" role="alert">저장된 이름을 읽지 못했습니다. ${readError}</div>`}
    ${saved !== null && saved.refusal !== null && html`<div className="ap-error" role="alert">시크릿을 읽지 못해 이 Keeper의 명령이 실행되지 않습니다. ${saved.refusal}</div>`}
    ${saved !== null && saved.secrets.length > 0 && html`
      <ul className="kp-secret-list" aria-label="저장된 시크릿">
        ${saved.secrets.map((secret) => html`
          <li key=${rowKey(secret)}>
            <code>${secret.name}</code>
            <span className="kp-roster-sub">${SCOPE_NAME[secret.scope]}</span>
            ${secret.source === 'reference'
              ? html`<span className="kp-roster-sub">1Password · refs.toml에서 관리</span>`
              : html`
                <${ConfirmButton}
                  label=${`${secret.name} 삭제 (${SCOPE_NAME[secret.scope]})`}
                  question=${LOST[secret.scope]}
                  className="btn-ghost btn-sm"
                  isWaiting=${busy !== null}
                  onConfirm=${() => void remove(secret)}
                >${busy === rowKey(secret) ? '삭제 중…' : '삭제'}<//>
              `}
          </li>
        `)}
      </ul>
    `}
    <div className="kp-secret-fields" onKeyDown=${(event: KeyboardEvent) => {
      if (!isSubmitEnter(event) || event.repeat || !(event.target instanceof HTMLInputElement)) return
      event.preventDefault()
      void save()
    }}>
      <label className="ap-field">
        <span>이름</span>
        <input ref=${nameRef} type="text" className="kp-input mono" placeholder="ENV_VAR_NAME" readOnly=${busy !== null}
          aria-label="시크릿 이름" value=${name}
          onInput=${(e: SyntheticEvent) => setName((e.currentTarget as HTMLInputElement).value)} />
      </label>
      <label className="ap-field">
        <span>값</span>
        <input type="password" className="kp-input" autoComplete="new-password" readOnly=${busy !== null}
          aria-label="시크릿 값" value=${value}
          onInput=${(e: SyntheticEvent) => setValue((e.currentTarget as HTMLInputElement).value)} />
      </label>
      <label className="ap-field">
        <span>쓸 Keeper</span>
        <select className="kp-input" disabled=${busy !== null} aria-label="시크릿 범위" value=${scope}
          onChange=${(e: SyntheticEvent) => setScope((e.currentTarget as HTMLSelectElement).value as SecretScope)}>
          <option value="keeper">${SCOPE_NAME.keeper}</option>
          <option value="shared">${SCOPE_NAME.shared}</option>
        </select>
      </label>
      <button type="button" className="btn-primary" aria-disabled=${busy !== null} onClick=${() => void save()}>
        ${busy === 'save' ? '저장 중…' : '시크릿 저장'}
      </button>
    </div>
    ${error !== null && html`<div className="ap-error" role="alert">${error}</div>`}
  `
}
