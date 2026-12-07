/**
 * Account → Personal Access Tokens (PATs) tab.
 * Wired to `GET/POST/DELETE /api/v1/auth/pats`.
 * Issued raw tokens are held strictly in ephemeral component memory and wiped on `pagehide` / unmount.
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
import {
  issuePat,
  listPats,
  revokePat,
  type IssuedPat,
  type PatRecord,
  type PatUsePreset,
} from './wire'

type ExpiryChoice = 'never' | '7d' | '30d' | '90d'

function computeExpiresAtMs(choice: ExpiryChoice): number | null {
  const dayMs = 86_400_000
  switch (choice) {
    case 'never': return null
    case '7d': return Date.now() + 7 * dayMs
    case '30d': return Date.now() + 30 * dayMs
    case '90d': return Date.now() + 90 * dayMs
  }
}

function formatDate(ms: number | null): string {
  if (ms === null) return '만료 없음'
  return new Date(ms).toISOString().slice(0, 16).replace('T', ' ')
}

export function PatsTab(): ReactElement {
  const epoch = sessionEpoch.value
  const [pats, setPats] = useState<readonly PatRecord[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [preset, setPreset] = useState<PatUsePreset>('read_only')
  const [expiry, setExpiry] = useState<ExpiryChoice>('30d')
  const [issuing, setIssuing] = useState(false)
  const [issued, setIssued] = useState<IssuedPat | null>(null)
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
    const res = await listPats(undefined, ctrl.signal)
    if (!mountedRef.current || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (res.ok) {
      setPats(res.value)
      setLoadedOnce(true)
    } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
      setError(res.error.message)
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    mountedRef.current = true
    setPats([])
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
      const res = await issuePat(preset, computeExpiresAtMs(expiry))
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      setIssued(res.value)
      pushShellToast('새 Personal Access Token이 발급되었습니다.', 'success')
      await reload()
    } finally {
      if (mountedRef.current) setIssuing(false)
    }
  }

  const handleRevoke = async (id: string) => {
    const startEpoch = currentSessionEpoch()
    setRevokingId(id)
    try {
      const res = await revokePat(id)
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setError(res.error.message)
        return
      }
      pushShellToast(`토큰 폐기 완료 (${id})`, 'info')
      await reload()
    } finally {
      if (mountedRef.current) setRevokingId(null)
    }
  }

  return html`
    <div className="ap-acct-stack" data-testid="account-pats-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">Issue Personal Access Token</h2>
            <p className="ap-card-sub">
              Scoped bearer credentials for CLI / MCP clients. Raw secrets are shown once and never stored in browser storage.
            </p>
          </div>
        </header>

        <form className="ap-form-row" onSubmit=${(e: SyntheticEvent) => { void handleIssue(e) }}>
          <label className="ap-field">
            <span>Scope Preset</span>
            <select
              className="ap-input"
              value=${preset}
              onChange=${(e: SyntheticEvent) => setPreset((e.currentTarget as HTMLSelectElement).value as PatUsePreset)}
            >
              <option value="read_only">Read-Only (whoami & state)</option>
              <option value="mcp">MCP Full (Keeper turns, tools & own providers)</option>
            </select>
          </label>

          <label className="ap-field">
            <span>Expiration</span>
            <select
              className="ap-input"
              value=${expiry}
              onChange=${(e: SyntheticEvent) => setExpiry((e.currentTarget as HTMLSelectElement).value as ExpiryChoice)}
            >
              <option value="7d">7 days</option>
              <option value="30d">30 days</option>
              <option value="90d">90 days</option>
              <option value="never">No expiration</option>
            </select>
          </label>

          <button type="submit" className="btn-primary" disabled=${issuing}>
            ${issuing ? 'Issuing…' : 'Issue Token'}
          </button>
        </form>

        ${issued && html`
          <div className="ap-secret-box" role="status" data-testid="issued-pat-secret">
            <div className="ap-secret-head">
              <strong>One-time token issued (${issued.id}) — copy now; it cannot be shown again.</strong>
              <button type="button" className="btn-ghost" onClick=${() => setIssued(null)}>Dismiss</button>
            </div>
            <div className="ap-secret-value">
              <code className="mono">${issued.token}</code>
              <button
                type="button"
                className="btn-primary"
                onClick=${() => {
                  void copyToClipboard(issued.token).then((copied) => {
                    if (copied) {
                      pushShellToast('토큰을 클립보드에 복사했습니다.', 'success')
                    } else {
                      pushShellToast('클립보드 복사에 실패했습니다. 토큰을 직접 선택해 복사하세요.', 'error')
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
          <h2 className="ap-card-title">Issued Tokens (${pats.length})</h2>
          <button type="button" className="btn-ghost" onClick=${() => { void reload() }}>Refresh</button>
        </header>

        ${error && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${error}</div>`}
        ${loading
          ? html`<p className="ap-muted">토큰 목록을 불러오는 중…</p>`
          : pats.length === 0
            ? (error || !loadedOnce ? null : html`<p className="ap-muted">발급된 Personal Access Token이 없습니다.</p>`)
            : html`
                <ul className="ap-acct-list">
                  ${pats.map((pat) => html`
                    <li key=${pat.id} className="ap-acct-row" data-pat-id=${pat.id}>
                      <div>
                        <div className="ap-acct-row-top">
                          <code className="mono">${pat.id}</code>
                          <span className=${`ap-badge ap-badge--${pat.status === 'open' ? 'ok' : pat.status === 'revoked' ? 'err' : 'muted'}`}>
                            ${pat.status}
                          </span>
                        </div>
                        <div className="ap-muted mono">
                          issued ${formatDate(pat.issuedAtMs)} · expires ${formatDate(pat.expiresAtMs)}
                        </div>
                        <div className="ap-muted mono">
                          effects: ${pat.scope.effects === 'all' ? 'all' : pat.scope.effects.join(', ')}
                        </div>
                      </div>
                      ${pat.status === 'open' && html`
                        <button
                          type="button"
                          className="btn-ghost"
                          disabled=${revokingId === pat.id}
                          onClick=${() => { void handleRevoke(pat.id) }}
                        >
                          ${revokingId === pat.id ? 'Revoking…' : 'Revoke'}
                        </button>
                      `}
                    </li>
                  `)}
                </ul>
              `}
      </section>
    </div>
  `
}
