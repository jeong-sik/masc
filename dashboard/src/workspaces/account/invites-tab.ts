/**
 * Account → Admin-Only Invitations Tab.
 * Wired to `GET/POST/DELETE /api/v1/auth/invites`.
 */

import { html } from '../../lib/html'
import {
  type ReactElement,
  useCallback,
  useEffect,
  useRef,
  useState,
  type SyntheticEvent,
} from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { pushShellToast } from '../../shell/shell-state'
import { ShortId } from '../../components/common/short-id'
import { shortIdentifier } from '../../lib/short-id'
import {
  issueInvite,
  listInvites,
  revokeInvite,
  type InviteRecord,
  type InviteRole,
  type IssuedInvite,
} from './wire'

function formatInviteStatus(status: InviteRecord['status']): string {
  switch (status.kind) {
    case 'consumed': return `consumed (${shortIdentifier(status.joined)})`
    default: return status.kind
  }
}

export function InvitesTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [invites, setInvites] = useState<readonly InviteRecord[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [role, setRole] = useState<InviteRole>('member')
  const [issuing, setIssuing] = useState(false)
  const [issued, setIssued] = useState<IssuedInvite | null>(null)
  const [revokingId, setRevokingId] = useState<string | null>(null)
  const [loadedOnce, setLoadedOnce] = useState(false)
  const mountedRef = useRef(true)
  const loadAbortRef = useRef<AbortController | null>(null)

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
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setInvites([])
    setLoadedOnce(false)
    setError(null)
    setIssued(null)
    setRevokingId(null)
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

  const handleIssue = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (issuing) return
    const startEpoch = currentSessionEpoch()
    setIssuing(true)
    setError(null)
    try {
      const res = await issueInvite(role)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      setIssued(res.value)
      pushShellToast(`초대 링크가 생성되었습니다 (${role}).`, 'success')
      await reload()
    } finally {
      if (mountedRef.current) setIssuing(false)
    }
  }

  const handleRevoke = async (id: string) => {
    const startEpoch = currentSessionEpoch()
    setRevokingId(id)
    try {
      const res = await revokeInvite(id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      pushShellToast(`초대 취소 완료 (${id})`, 'info')
      await reload()
    } finally {
      if (mountedRef.current) setRevokingId(null)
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
            <h2 className="ap-card-title">Create Invitation</h2>
            <p className="ap-card-sub">
              One-time onboarding links for new Members or Admins. Token fragment is shown only once.
            </p>
          </div>
        </header>

        <form className="ap-form-row" onSubmit=${(e: SyntheticEvent) => { void handleIssue(e) }}>
          <label className="ap-field">
            <span>Role</span>
            <select
              className="ap-input"
              value=${role}
              onChange=${(e: SyntheticEvent) => setRole((e.currentTarget as HTMLSelectElement).value as InviteRole)}
            >
              <option value="member">Member (Worker)</option>
              <option value="admin">Admin</option>
            </select>
          </label>
          <button type="submit" className="btn-primary" disabled=${issuing}>
            ${issuing ? 'Creating…' : 'Create Invite Link'}
          </button>
        </form>

        ${issued && html`
          <div className="ap-secret-box" role="status" data-testid="issued-invite-link">
            <div className="ap-secret-head">
              <strong>One-time invite link (${issued.role})</strong>
              <button type="button" className="btn-ghost" onClick=${() => setIssued(null)}>Dismiss</button>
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
                Copy
              </button>
            </div>
          </div>
        `}
      </section>

      <section className="ap-card">
        <header className="ap-card-head">
          <h2 className="ap-card-title">Invitations (${invites.length})</h2>
          <button type="button" className="btn-ghost" onClick=${() => { void reload() }}>Refresh</button>
        </header>

        ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}
        ${loading
          ? html`<p className="ap-muted">초대 목록을 불러오는 중…</p>`
          : invites.length === 0
            ? (error || !loadedOnce ? null : html`<p className="ap-muted">발급된 초대가 없습니다.</p>`)
            : html`
                <ul className="ap-acct-list">
                  ${invites.map((inv) => {
                    const canRevoke =
                      inv.status.kind === 'open'
                      || inv.status.kind === 'expired'
                      || inv.status.kind === 'revocation_pending'
                    return html`
                      <li key=${inv.id} className="ap-acct-row" data-invite-id=${inv.id}>
                        <div>
                          <div className="ap-acct-row-top">
                            <${ShortId} value=${inv.id} what="초대 ID" />
                            <span className=${`ap-badge ap-badge--${inv.role === 'admin' ? 'brass' : 'muted'}`}>
                              ${inv.role}
                            </span>
                            <span className=${`ap-badge ap-badge--${inv.status.kind === 'open' ? 'ok' : inv.status.kind === 'revocation_pending' ? 'warn' : 'muted'}`}>
                              ${formatInviteStatus(inv.status)}
                            </span>
                          </div>
                          <div className="ap-muted mono">
                            issuer: ${inv.issuer.kind === 'local_operator' ? 'local_operator' : shortIdentifier(inv.issuer.userId)} ·
                            expires ${new Date(inv.expiresAtMs).toISOString().slice(0, 16).replace('T', ' ')}
                          </div>
                        </div>
                        ${canRevoke && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            disabled=${revokingId === inv.id}
                            onClick=${() => { void handleRevoke(inv.id) }}
                          >
                            ${revokingId === inv.id ? 'Revoking…' : 'Revoke'}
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
