/**
 * Account → Admin-Only Sign-In Allowlist Tab.
 * Wired to `GET/POST/DELETE /api/v1/auth/allowlist`.
 */

import { html } from '../../lib/html'
import { canRestoreFocus } from '../../lib/focus-scope'
import { preventRepeatedEnter } from '../../lib/keyboard'
import {
  type ReactElement,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { classifyOutboxApiError } from '../../core/mutation-outbox'
import { pushShellToast } from '../../shell/shell-state'
import { ShortId } from '../../components/common/short-id'
import { registeredFor, useEntryChanges } from './entry-changes'
import { EntryForm, EntrySetBadge, NoSignInYet, nobodyCanComeIn } from './way-in'
import { allowlistStatusWords, consumedBy } from './words'
import {
  GOOGLE_SUB_RE,
  formatIdentity,
  listAllowlist,
  registerAllowlist,
  removeAllowlist,
  type RegistrableIdentity,
} from './wire'

export function AllowlistTab(): ReactElement {
  const { epoch, rows: entries, loading, loadedOnce, blocked, error, setError, reload, create, submitting } =
    useEntryChanges('allowlist', listAllowlist)
  const [provider, setProvider] = useState<'google' | 'github'>('google')
  const [rawIdentifier, setRawIdentifier] = useState('')
  const [permissionSetId, setPermissionSetId] = useState<string | null>(null)
  const [removingIds, setRemovingIds] = useState<ReadonlySet<string>>(() => new Set())
  const removingIdsRef = useRef<Set<string>>(new Set())
  const mountedRef = useRef(true)
  const identifierInputRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLUListElement>(null)
  const pendingRemoveFocusRef = useRef<{ readonly nextId: string | null; readonly origin: HTMLButtonElement; readonly epoch: number } | null>(null)

  useEffect(() => {
    mountedRef.current = true
    removingIdsRef.current.clear()
    setRemovingIds(new Set())
    setRawIdentifier('')
    setPermissionSetId(null)
    pendingRemoveFocusRef.current = null
    return () => { mountedRef.current = false }
  }, [epoch])

  const handleRegister = (event: SyntheticEvent) => {
    event.preventDefault()
    if (submitting || blocked) return
    const trimmed = rawIdentifier.trim()
    let identity: RegistrableIdentity
    if (provider === 'github') {
      const parsed = Number(trimmed)
      if (!Number.isSafeInteger(parsed) || parsed <= 0 || String(parsed) !== trimmed) {
        setError('GitHub user_id는 양의 정수여야 합니다.')
        return
      }
      identity = { provider: 'github', userId: parsed }
    } else {
      if (!GOOGLE_SUB_RE.test(trimmed)) {
        setError('Google sub는 공백 없는 1~255자 ASCII 문자열이어야 합니다.')
        return
      }
      identity = { provider: 'google', sub: trimmed }
    }

    void create(
      () => registerAllowlist(identity, permissionSetId),
      (reply, row, actor) => {
        if (!registeredFor(row, identity, permissionSetId, actor)) return false
        setRawIdentifier('')
        pushShellToast(reply.previouslyDeleted
          ? '허용 목록 등록 완료 (이전 삭제 계정은 새 사용자로 재가입합니다).'
          : '허용 목록에 등록되었습니다.', 'success')
        return true
      },
      '이 계정의 등록을 확인하지 못했습니다. 다시 등록하기 전에 목록의 로그인 제공자와 ID, 권한 묶음을 확인하세요.',
    )
  }

  useEffect(() => {
    if (loading || removingIds.size > 0) return
    const pending = pendingRemoveFocusRef.current
    if (!pending) return
    pendingRemoveFocusRef.current = null
    if (!isEpochCurrent(pending.epoch) || !canRestoreFocus(pending.origin)) return
    if (pending.nextId !== null) {
      const buttons = listRef.current?.querySelectorAll<HTMLButtonElement>('[data-allowlist-id] > button')
      const match = buttons
        ? Array.from(buttons).find((btn) => btn.closest<HTMLElement>('[data-allowlist-id]')?.dataset.allowlistId === pending.nextId)
        : undefined
      const target = match ?? buttons?.[0] ?? null
      if (target?.isConnected) {
        target.focus()
        return
      }
    }
    if (identifierInputRef.current?.isConnected) {
      identifierInputRef.current.focus()
    }
  }, [entries, loading, removingIds])

  const handleRemove = async (id: string, origin: HTMLButtonElement) => {
    if (blocked || removingIdsRef.current.has(id)) return
    const removable = entries.filter((entry) => entry.status.kind === 'open' || entry.status.kind === 'removal_pending')
    const idx = removable.findIndex((entry) => entry.id === id)
    const remaining = removable.filter((entry) => entry.id !== id)
    const nextEntry = idx >= 0
      ? (remaining[idx] ?? remaining[idx - 1] ?? null)
      : (remaining[0] ?? null)
    const startEpoch = currentSessionEpoch()
    setError(null)
    removingIdsRef.current.add(id)
    setRemovingIds((prev) => new Set(prev).add(id))
    try {
      const res = await removeAllowlist(id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        const uncertain = classifyOutboxApiError(res.error) === 'reconciling'
        setError(uncertain ? `허용 목록 제거 결과를 확인하지 못했습니다 (${id}). 최신 목록을 확인하세요.` : res.error.message)
        await reload()
        return
      }
      pushShellToast(`허용 목록 항목을 제거했습니다 (${id}).`, 'info')
      if (await reload() && mountedRef.current && isEpochCurrent(startEpoch)) {
        pendingRemoveFocusRef.current = { nextId: nextEntry?.id ?? null, origin, epoch: startEpoch }
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        removingIdsRef.current.delete(id)
        if (mountedRef.current) {
          setRemovingIds((prev) => {
            if (!prev.has(id)) return prev
            const next = new Set(prev)
            next.delete(id)
            return next
          })
        }
      }
    }
  }

  return html`
    <div className="ap-acct-stack" data-testid="account-allowlist-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">로그인 허용 목록에 추가</h2>
            <p className="ap-card-sub">
              허용 목록에 등록된 사람은 해당 제공자로 로그인할 때 구성원으로 가입합니다.
            </p>
          </div>
        </header>

        ${nobodyCanComeIn(authSession.value) ? html`<${NoSignInYet} />` : html`
          <${EntryForm} role="member" value=${permissionSetId} onChange=${setPermissionSetId} busy=${submitting || blocked}
            onSubmit=${(e: SyntheticEvent) => { void handleRegister(e) }}
            submit=${(disabled: boolean) => html`<button type="submit" className="btn-primary" disabled=${disabled} aria-busy=${submitting}>
              ${submitting ? '추가하는 중…' : '추가'}
            </button>`}>
            <label className="ap-field">
              <span>로그인 제공자</span>
              <select
                className="ap-input"
                name="provider"
                value=${provider}
                disabled=${submitting}
                onChange=${(e: SyntheticEvent) => {
                  setProvider((e.currentTarget as HTMLSelectElement).value as 'google' | 'github')
                  setRawIdentifier('')
                  setError(null)
                }}
              >
                <option value="google">Google OIDC (sub)</option>
                <option value="github">GitHub OAuth (user_id)</option>
              </select>
            </label>

            <label className="ap-field ap-field--grow">
              <span>${provider === 'google' ? 'Google sub' : 'GitHub 숫자 user_id'}</span>
              <input
                ref=${identifierInputRef}
                readOnly=${submitting}
                type="text"
                className="ap-input mono"
                spellCheck=${false}
                autoCapitalize="off"
                enterKeyHint="done"
                required
                placeholder=${provider === 'google' ? '109876543210987654321' : '1234567'}
                value=${rawIdentifier}
                onInput=${(e: SyntheticEvent) => setRawIdentifier((e.currentTarget as HTMLInputElement).value)}
              />
            </label>
          <//>
        `}
      </section>

      <section className="ap-card">
        <header className="ap-card-head">
          <h2 className="ap-card-title">허용 목록 (${entries.length})</h2>
          <${RefreshButton} onRefresh=${async () => { await reload() }} />
        </header>

        ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}
        ${loading
          ? html`<p className="ap-muted">허용 목록을 불러오는 중…</p>`
          : entries.length === 0
            ? (error || !loadedOnce ? null : html`<p className="ap-muted">등록된 허용 목록 항목이 없습니다.</p>`)
            : html`
                <ul ref=${listRef} className="ap-acct-list">
                  ${entries.map((entry) => {
                    const canRemove = entry.status.kind === 'open' || entry.status.kind === 'removal_pending'
                    const joined = consumedBy(entry.status)
                    const isRemoving = removingIds.has(entry.id)
                    return html`
                      <li key=${entry.id} className="ap-acct-row" data-allowlist-id=${entry.id}>
                        <div>
                          <div className="ap-acct-row-top">
                            <strong>${formatIdentity(entry.identity)}</strong>
                            <span className=${`ap-badge ap-badge--${entry.status.kind === 'open' ? 'ok' : entry.status.kind === 'removal_pending' ? 'warn' : 'muted'}`}>
                              ${allowlistStatusWords(entry.status)}
                            </span>
                            <${EntrySetBadge} set=${entry.permissionSet} />
                            ${joined !== null && html`<${ShortId} value=${joined} what="사용한 계정 ID" />`}
                          </div>
                          <div className="ap-muted mono">
                            id=${entry.id} · 등록자=${entry.registrar}
                          </div>
                        </div>
                        ${canRemove && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            disabled=${isRemoving || blocked}
                            aria-busy=${isRemoving}
                            onKeyDown=${preventRepeatedEnter}
                            onClick=${(event: { currentTarget: HTMLButtonElement }) => { void handleRemove(entry.id, event.currentTarget) }}
                          >
                            ${isRemoving ? '제거하는 중…' : '제거'}
                          </button>
                        `}
                      </li>
                    `
                  })}
                </ul>
              `}
      </section>
    </div>
  `
}
