/**
 * Account → Admin-Only Invitations Tab.
 * Wired to `GET/POST/DELETE /api/v1/auth/invites`.
 */

import { html } from '../../lib/html'
import { canRestoreFocus } from '../../lib/focus-scope'
import { preventRepeatedEnter } from '../../lib/keyboard'
import {
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession, currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { useUnnamedReads } from '../../core/followed-reads'
import { pushShellToast } from '../../shell/shell-state'
import { ShortId } from '../../components/common/short-id'
import { EntrySetBadge, NoSignInYet, PermissionSetField, nobodyCanComeIn } from './way-in'
import { LOCAL_OPERATOR_WORDS, consumedBy, inviteRoleWords, inviteStatusWords } from './words'
import {
  issueInvite,
  listInvites,
  revokeInvite,
  type InviteRecord,
  type InviteRole,
  type IssuedInvite,
} from './wire'

export function InvitesTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [invites, setInvites] = useState<readonly InviteRecord[]>([])
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [role, setRole] = useState<InviteRole>('member')
  const [permissionSetId, setPermissionSetId] = useState<string | null>(null)
  const [issuing, setIssuing] = useState(false)
  const [issued, setIssued] = useState<IssuedInvite | null>(null)
  const [revokingIds, setRevokingIds] = useState<ReadonlySet<string>>(() => new Set())
  const revokingIdsRef = useRef<Set<string>>(new Set())
  const [loadedOnce, setLoadedOnce] = useState(false)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)
  const submitRef = useRef<HTMLButtonElement>(null)
  const listRef = useRef<HTMLUListElement>(null)
  const restoreIssuedFocusRef = useRef(false)
  const pendingRevokeFocusRef = useRef<{ readonly nextId: string | null; readonly origin: HTMLButtonElement; readonly epoch: number } | null>(null)

  const reload = useCallback(async () => {
    loadAbortRef.current?.abort()
    const ctrl = new AbortController()
    loadAbortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setLoading(true)
    setError(null)
    const res = await listInvites(undefined, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      setInvites(res.value)
      setLoadedOnce(true)
    } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
      setError(res.error.message)
    }
    setLoading(false)
    return res.ok
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setInvites([])
    setLoadedOnce(false)
    setError(null)
    setIssued(null)
    revokingIdsRef.current.clear()
    setRevokingIds(new Set())
    restoreIssuedFocusRef.current = false
    pendingRevokeFocusRef.current = null
    void reload()
    const onPageHide = () => setIssued(null)
    window.addEventListener('pagehide', onPageHide)
    return () => {
      mountedRef.current = false
      loadAbortRef.current?.abort()
      window.removeEventListener('pagehide', onPageHide)
      setIssued(null)
    }
  }, [reload, epoch])
  useUnnamedReads(() => { void reload() })

  const handleIssue = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (issuing) return
    const startEpoch = currentSessionEpoch()
    setIssuing(true)
    setError(null)
    try {
      const res = await issueInvite(role === 'admin' ? { role } : { role, permissionSetId })
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      setIssued(res.value)
      pushShellToast(`초대 링크를 생성했습니다 (${inviteRoleWords(role)}).`, 'success')
      await reload()
    } finally {
      if (mountedRef.current) setIssuing(false)
    }
  }

  useEffect(() => {
    if (issued !== null || !restoreIssuedFocusRef.current) return
    restoreIssuedFocusRef.current = false
    if (submitRef.current?.isConnected) {
      submitRef.current.focus()
    }
  }, [issued])

  useEffect(() => {
    if (loading || revokingIds.size > 0) return
    const pending = pendingRevokeFocusRef.current
    if (!pending) return
    pendingRevokeFocusRef.current = null
    if (!isEpochCurrent(pending.epoch) || !canRestoreFocus(pending.origin)) return
    if (pending.nextId !== null) {
      const buttons = listRef.current?.querySelectorAll<HTMLButtonElement>('[data-invite-id] > button')
      const match = buttons
        ? Array.from(buttons).find((btn) => btn.closest<HTMLElement>('[data-invite-id]')?.dataset.inviteId === pending.nextId)
        : undefined
      const target = match ?? buttons?.[0] ?? null
      if (target?.isConnected) {
        target.focus()
        return
      }
    }
    if (submitRef.current?.isConnected) {
      submitRef.current.focus()
    }
  }, [invites, loading, revokingIds])

  const handleRevoke = async (id: string, origin: HTMLButtonElement) => {
    if (revokingIdsRef.current.has(id)) return
    const revocable = invites.filter(
      (inv) =>
        inv.status.kind === 'open'
        || inv.status.kind === 'expired'
        || inv.status.kind === 'revocation_pending'
        || inv.status.kind === 'issuer_ended',
    )
    const idx = revocable.findIndex((inv) => inv.id === id)
    const remaining = revocable.filter((inv) => inv.id !== id)
    const nextInvite = idx >= 0
      ? (remaining[idx] ?? remaining[idx - 1] ?? null)
      : (remaining[0] ?? null)
    const startEpoch = currentSessionEpoch()
    revokingIdsRef.current.add(id)
    setRevokingIds((prev) => new Set(prev).add(id))
    try {
      const res = await revokeInvite(id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      pushShellToast(`초대를 해지했습니다 (${id}).`, 'info')
      if (await reload() && mountedRef.current && isEpochCurrent(startEpoch)) {
        pendingRevokeFocusRef.current = { nextId: nextInvite?.id ?? null, origin, epoch: startEpoch }
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        revokingIdsRef.current.delete(id)
        if (mountedRef.current) {
          setRevokingIds((prev) => {
            if (!prev.has(id)) return prev
            const next = new Set(prev)
            next.delete(id)
            return next
          })
        }
      }
    }
  }

  const fullInviteUrl = issued && typeof window !== 'undefined'
    ? new URL(issued.link, window.location.origin).href
    : issued?.link ?? ''

  return html`
    <div className="ap-acct-stack" data-testid="account-invites-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">초대 만들기</h2>
            <p className="ap-card-sub">
              새 구성원·관리자용 일회용 초대 링크입니다. 토큰은 한 번만 표시합니다.
            </p>
          </div>
        </header>

        ${nobodyCanComeIn(authSession.value) ? html`<${NoSignInYet} />` : html`
          <form className="ap-form-row" onSubmit=${(e: SyntheticEvent) => { void handleIssue(e) }}>
            <label className="ap-field">
              <span>역할</span>
              <select
                className="ap-input"
                name="role"
                value=${role}
                onChange=${(e: SyntheticEvent) => setRole((e.currentTarget as HTMLSelectElement).value as InviteRole)}
              >
                <option value="member">구성원</option>
                <option value="admin">관리자</option>
              </select>
            </label>
            ${role === 'member' && html`<${PermissionSetField} value=${permissionSetId} onChange=${setPermissionSetId} />`}
            <button ref=${submitRef} type="submit" className="btn-primary" disabled=${issuing} aria-busy=${issuing}>
              ${issuing ? '만드는 중…' : '초대 링크 만들기'}
            </button>
          </form>
        `}

        ${issued && html`
          <div className="ap-secret-box" role="status" data-testid="issued-invite-link">
            <div className="ap-secret-head">
              <strong>일회용 초대 링크 (${inviteRoleWords(issued.role)})</strong>
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => {
                  restoreIssuedFocusRef.current = true
                  setIssued(null)
                }}
              >닫기</button>
            </div>
            <div className="ap-secret-value">
              <code className="mono">${fullInviteUrl}</code>
              <button
                type="button"
                className="btn-primary"
                onClick=${() => {
                  void copyToClipboard(fullInviteUrl).then((copied) => {
                    if (copied) {
                      pushShellToast('초대 링크를 복사했습니다.', 'success')
                    } else {
                      pushShellToast('클립보드 복사에 실패했습니다. 링크를 직접 선택해 복사하세요.', 'error')
                    }
                  })
                }}
              >
                복사
              </button>
            </div>
          </div>
        `}
      </section>

      <section className="ap-card">
        <header className="ap-card-head">
          <h2 className="ap-card-title">초대 (${invites.length})</h2>
          <${RefreshButton} onRefresh=${reload} />
        </header>

        ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}
        <div role="status">
          ${loading && html`<p className="ap-muted">초대 목록을 불러오는 중…</p>`}
        </div>
        ${loading
          ? null
          : invites.length === 0
            ? (error || !loadedOnce ? null : html`<p className="ap-muted">발급된 초대가 없습니다.</p>`)
            : html`
                <ul ref=${listRef} className="ap-acct-list">
                  ${invites.map((inv) => {
                    const canRevoke =
                      inv.status.kind === 'open'
                      || inv.status.kind === 'expired'
                      || inv.status.kind === 'revocation_pending'
                      || inv.status.kind === 'issuer_ended'
                    const joined = consumedBy(inv.status)
                    const isRevoking = revokingIds.has(inv.id)
                    return html`
                      <li key=${inv.id} className="ap-acct-row" data-invite-id=${inv.id}>
                        <div>
                          <div className="ap-acct-row-top">
                            <${ShortId} value=${inv.id} what="초대 ID" />
                            <span className=${`ap-badge ap-badge--${inv.role === 'admin' ? 'brass' : 'muted'}`}>
                              ${inviteRoleWords(inv.role)}
                            </span>
                            <${EntrySetBadge} set=${inv.permissionSet} />
                            <span className=${`ap-badge ap-badge--${inv.status.kind === 'open' ? 'ok' : inv.status.kind === 'revocation_pending' || inv.status.kind === 'issuer_ended' ? 'warn' : 'muted'}`}>
                              ${inviteStatusWords(inv.status)}
                            </span>
                            ${joined !== null && html`<${ShortId} value=${joined} what="사용한 계정 ID" />`}
                          </div>
                          <div className="ap-muted mono">
                            발급: ${inv.issuer.kind === 'local_operator' ? LOCAL_OPERATOR_WORDS : html`<${ShortId} value=${inv.issuer.userId} what="발급자 ID" />`} ·
                            만료 ${new Date(inv.expiresAtMs).toISOString().slice(0, 16).replace('T', ' ')}
                          </div>
                        </div>
                        ${canRevoke && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            disabled=${isRevoking}
                            aria-busy=${isRevoking}
                            onKeyDown=${preventRepeatedEnter}
                            onClick=${(event: { currentTarget: HTMLButtonElement }) => { void handleRevoke(inv.id, event.currentTarget) }}
                          >
                            ${isRevoking ? '해지하는 중…' : '해지'}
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
