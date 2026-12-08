/**
 * Account → Profile & Sessions tab (`signed_in`).
 * Displays live `/api/v1/auth/whoami`, role badge, session epoch, sign-out,
 * multi-workspace target management (add/switch/remove), and appearance/microphone prefs.
 */

import { html } from '../../lib/html'
import { type ReactElement, useEffect, useState, type SyntheticEvent } from 'react'
import {
  activeWorkspaceId,
  bootstrapAuthSession,
  currentSessionEpoch,
  isEpochCurrent,
  reconcileSessionWhoami,
  registerWorkspaceTargets,
  sameOriginBasePath,
  selectWorkspace,
  sessionEpoch,
  workspaceTargets,
  type AuthSession,
} from '../../core/auth'
import { startObserverStream } from '../../core/observer'
import { pushShellToast } from '../../shell/shell-state'
import { ShortId } from '../../components/common/short-id'
import { AppearancePanel } from '../settings/appearance-panel'
import { MicrophonePrefsPanel } from '../settings/microphone-prefs-panel'
import { fetchWhoami, formatIdentityProviderName, postLogout, type WhoamiInfo } from './wire'

const INVALID_BASE_URL = '올바른 경로 접두사(/workspace-b) 또는 동일 Origin URL을 입력하세요.'

type SignedInSession = Extract<AuthSession, { readonly kind: 'signed_in' }>

export function ProfileSessionsTab({
  session,
}: {
  readonly session: SignedInSession
}): ReactElement {
  const [whoami, setWhoami] = useState<WhoamiInfo | null>(null)
  const [whoamiError, setWhoamiError] = useState<string | null>(null)
  const [signingOut, setSigningOut] = useState(false)
  const [wsLabel, setWsLabel] = useState('')
  const [wsBaseUrl, setWsBaseUrl] = useState('')
  const [wsError, setWsError] = useState<string | null>(null)
  const [prefsTab, setPrefsTab] = useState<'appearance' | 'microphone'>('appearance')
  const [prefsOpen, setPrefsOpen] = useState(true)
  const targets = workspaceTargets.value
  const activeWs = activeWorkspaceId.value
  const epoch = sessionEpoch.value

  useEffect(() => {
    let cancelled = false
    const ctrl = new AbortController()
    const startEpoch = currentSessionEpoch()
    setWhoami(null)
    setWhoamiError(null)
    void fetchWhoami(undefined, ctrl.signal).then((res) => {
      if (cancelled || ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok) {
        if (!reconcileSessionWhoami(startEpoch, res.value.id, res.value.role)) return
        setWhoami(res.value)
      } else if (res.error.kind === 'unauthorized') {
        reconcileSessionWhoami(startEpoch, null)
      } else if (res.error.kind !== 'epoch_stale' && res.error.kind !== 'aborted') {
        setWhoamiError(res.error.message)
      }
    })
    return () => {
      cancelled = true
      ctrl.abort()
    }
  }, [session.accountId, epoch])

  const verifiedWhoami = whoami !== null && whoami.id === session.accountId ? whoami : null
  const accountId = verifiedWhoami?.id ?? session.accountId

  const handleSignOut = async () => {
    if (signingOut) return
    setSigningOut(true)
    try {
      const res = await postLogout()
      if (!res.ok && res.error.kind !== 'unauthorized') {
        pushShellToast(`로그아웃 실패: ${res.error.message}`, 'error')
        return
      }
      pushShellToast('로그아웃되었습니다.', 'info')
      await bootstrapAuthSession()
    } finally {
      setSigningOut(false)
    }
  }

  const handleAddWorkspace = (event: SyntheticEvent) => {
    event.preventDefault()
    setWsError(null)
    const label = wsLabel.trim()
    const baseUrl = wsBaseUrl.trim()
    if (!label) {
      setWsError('워크스페이스 이름을 입력하세요.')
      return
    }
    let normalizedBaseUrl: string | undefined
    if (baseUrl) {
      if (/^\/(?!\/)/.test(baseUrl) && sameOriginBasePath(baseUrl) !== null) {
        normalizedBaseUrl = baseUrl.replace(/\/+$/, '') || '/'
      } else {
        try {
          const parsed = new URL(baseUrl)
          if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
            setWsError('동일 Origin의 http(s) URL 또는 상대 경로 접두사(예: /workspace-b)만 등록할 수 있습니다.')
            return
          }
          if (typeof window !== 'undefined' && window.location?.origin && parsed.origin !== window.location.origin) {
            setWsError('교차 출처(Cross-Origin) URL은 보안 정책상 차단됩니다. 동일 Origin URL 또는 상대 경로 접두사(/prefix)를 사용하세요.')
            return
          }
          if (sameOriginBasePath(baseUrl) === null) {
            setWsError(INVALID_BASE_URL)
            return
          }
          normalizedBaseUrl = `${parsed.origin}${parsed.pathname.replace(/\/+$/, '')}`
        } catch {
          setWsError(INVALID_BASE_URL)
          return
        }
      }
    }
    const slug = label.toLowerCase().replace(/[^a-z0-9-]+/g, '-').replace(/^-|-$/g, '') || `ws-${Date.now()}`
    let id = slug
    let suffix = targets.length + 1
    while (targets.some((t) => t.id === id)) {
      id = `${slug}-${suffix}`
      suffix += 1
    }
    registerWorkspaceTargets([
      ...targets,
      { id, label, ...(normalizedBaseUrl ? { baseUrl: normalizedBaseUrl } : {}) },
    ])
    setWsLabel('')
    setWsBaseUrl('')
    pushShellToast(`워크스페이스 추가됨: ${label}`, 'success')
  }

  const handleRemoveWorkspace = (id: string) => {
    if (targets.length <= 1) return
    registerWorkspaceTargets(targets.filter((t) => t.id !== id))
    pushShellToast(`워크스페이스 제거됨 (${id})`, 'info')
  }

  return html`
    <div className="ap-acct-stack" data-testid="account-profile-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">Profile & Active Browser Session</h2>
            <p className="ap-card-sub">
              Cookie-authenticated same-origin session with CSRF header protection (zero tokens stored in Web Storage).
            </p>
          </div>
          <button
            type="button"
            className="btn-ghost"
            disabled=${signingOut}
            onClick=${() => { void handleSignOut() }}
          >
            ${signingOut ? 'Signing out…' : 'Sign out'}
          </button>
        </header>

        <dl className="ap-kv-grid mono">
          ${session.displayName !== accountId && html`<div><dt>Principal</dt><dd>${session.displayName}</dd></div>`}
          <div><dt>Account ID</dt><dd><${ShortId} value=${accountId} what="계정 ID" /></dd></div>
          <div><dt>Role</dt><dd>${session.role === 'admin' ? 'Admin' : session.role === 'worker' ? 'Worker (Member)' : 'Player'}</dd></div>
          <div><dt>Email</dt><dd>${session.email ?? '없음'}</dd></div>
          <div><dt>Sign-in</dt><dd data-testid="profile-sign-in">${formatIdentityProviderName(verifiedWhoami?.identityProvider ?? null)}</dd></div>
        </dl>

        <details className="ap-advanced">
          <summary>세션 기술 정보</summary>
          <dl className="ap-kv-grid mono">
            <div><dt>Session Epoch</dt><dd className="tnum">${String(epoch)}</dd></div>
            <div><dt>CSRF Guard</dt><dd>${session.csrfToken ? 'Active' : 'Missing'}</dd></div>
          </dl>
        </details>

        ${whoamiError && html`
          <div className="ap-inline-alert ap-inline-alert--warn" role="alert">
            whoami 조회 실패: ${whoamiError}
          </div>
        `}
      </section>

      <section className="ap-card">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">Connected Workspace Targets (${targets.length})</h2>
            <p className="ap-card-sub">
              Switching workspace increments the monotonic session epoch and drops stale in-flight fetches.
            </p>
          </div>
        </header>

        <ul className="ap-acct-list">
          ${targets.map((target) => {
            const active = target.id === activeWs
            return html`
              <li key=${target.id} className="ap-acct-row" data-ws-row=${target.id}>
                <div>
                  <strong>${target.label}</strong>
                  <div className="mono ap-muted">${target.baseUrl ?? 'same-origin'} · id=${target.id}</div>
                </div>
                <div className="ap-acct-actions">
                  <button
                    type="button"
                    className=${active ? 'btn-primary' : 'btn-ghost'}
                    disabled=${active}
                    onClick=${() => {
                      if (selectWorkspace(target.id)) {
                        pushShellToast(`워크스페이스 전환: ${target.label}`, 'info')
                        void startObserverStream()
                      }
                    }}
                  >
                    ${active ? 'Active' : 'Switch'}
                  </button>
                  ${targets.length > 1 && target.id !== 'default' && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      onClick=${() => handleRemoveWorkspace(target.id)}
                    >
                      Remove
                    </button>
                  `}
                </div>
              </li>
            `
          })}
        </ul>

        <form className="ap-form-row" onSubmit=${handleAddWorkspace}>
          <label className="ap-field">
            <span>Workspace Label</span>
            <input
              type="text"
              className="ap-input"
              placeholder="e.g. Staging MASC"
              value=${wsLabel}
              onInput=${(e: SyntheticEvent) => setWsLabel((e.currentTarget as HTMLInputElement).value)}
            />
          </label>
          <label className="ap-field ap-field--grow">
            <span>Same-Origin Path Prefix or URL (optional)</span>
            <input
              type="text"
              className="ap-input mono"
              placeholder="/workspace-b"
              value=${wsBaseUrl}
              onInput=${(e: SyntheticEvent) => setWsBaseUrl((e.currentTarget as HTMLInputElement).value)}
            />
          </label>
          <button type="submit" className="btn-ghost">Add Workspace</button>
        </form>
        ${wsError && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${wsError}</div>`}
      </section>

      <section className="ap-card" data-testid="account-user-prefs">
        <header className="ap-card-head">
          <div>
            <h2 className="ap-card-title">Appearance & Microphone</h2>
            <p className="ap-card-sub">
              Theme, font size, layout density, and microphone settings for this browser.
            </p>
          </div>
          <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            ${prefsOpen && html`
              <div className="up-tabs" role="tablist" aria-label="개인 환경설정 탭">
                <button
                  type="button"
                  role="tab"
                  className=${`up-tab${prefsTab === 'appearance' ? ' is-active' : ''}`}
                  aria-selected=${prefsTab === 'appearance'}
                  data-testid="prefs-tab-appearance"
                  onClick=${() => setPrefsTab('appearance')}
                >
                  화면 & 테마
                </button>
                <button
                  type="button"
                  role="tab"
                  className=${`up-tab${prefsTab === 'microphone' ? ' is-active' : ''}`}
                  aria-selected=${prefsTab === 'microphone'}
                  data-testid="prefs-tab-microphone"
                  onClick=${() => setPrefsTab('microphone')}
                >
                  마이크
                </button>
              </div>
            `}
            <button
              type="button"
              className="btn-ghost"
              aria-expanded=${prefsOpen}
              onClick=${() => setPrefsOpen((v) => !v)}
            >
              ${prefsOpen ? '접기' : '펼치기'}
            </button>
          </div>
        </header>

        ${prefsOpen && (prefsTab === 'appearance'
          ? html`<${AppearancePanel} />`
          : html`<${MicrophonePrefsPanel} />`)}
      </section>
    </div>
  `
}
