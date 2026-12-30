/** Account → 프로필 · 화면: who is signed in and where, how this browser shows the dashboard and hears, and the
 *  workspaces it can switch to. */

import { html } from '../../lib/html'
import { type ReactElement, useEffect, useState, type SyntheticEvent } from 'react'
import {
  activeWorkspaceId,
  bootstrapAuthSession,
  currentSessionEpoch,
  isEpochCurrent,
  reconcileDeniedWhoami,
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
import { ROLE_WORDS } from './words'
import { permissionWords, useAccessRead } from './member-access'
import { WorldAccessSummary } from './world-access'
import { AppearancePanel } from './appearance-panel'
import { MicrophonePanel } from './microphone-panel'
import { SessionsPanel } from './sessions-panel'
import { fetchWhoami, formatIdentityProviderName, postLogout, type WhoamiInfo } from './wire'

const WRONG_ADDRESS = '이 사이트 안의 주소만 넣을 수 있습니다. /workspace-b처럼 적으세요. //와 \\는 쓸 수 없습니다.'

/** The path on this site a typed address stands for, or null when it is not one of this site.
 *  `staging.example.com` would resolve to a path here, so only a path or a full URL is read. */
const workspacePath = (typed: string): string | null =>
  /^(\/|https?:\/\/)/i.test(typed) ? sameOriginBasePath(typed) : null

/** Where a workspace is, as a person would type it in the browser. */
function workspaceAddress(baseUrl = '/'): string {
  const path = sameOriginBasePath(baseUrl)
  return path === null ? baseUrl : window.location.origin + path
}

/** The existing Member read also says whether this account may open the World. */
function OwnPermissionSet({ userId }: { readonly userId: string }): ReactElement | null {
  const { shown } = useAccessRead(userId, 'self')
  switch (shown.kind) {
    case 'reading':
      return null
    case 'failed':
      return html`
        <div className="ap-inline-alert ap-inline-alert--warn" role="alert">
          내 권한을 확인하지 못했습니다. ${shown.message}
        </div>
      `
    case 'read': {
      const { permissionSet, runtimes, borrowedRuntimes, worldAccess } = shown.access
      const world = worldAccess && html`<${WorldAccessSummary} access=${worldAccess} own />`
      if (permissionSet === null || !permissionSet.applied) return world
      const lost = permissionSet.narrowedPermissions
      const closed = [...runtimes, ...borrowedRuntimes].filter(({ effects }) => effects.length === 0)
      return html`
        <div className="ap-acct-stack">
          ${world}
          <dl className="ap-kv-grid" data-testid="profile-permission-set">
            <div><dt>권한 묶음</dt><dd>${permissionSet.name}</dd></div>
            ${lost.length > 0 && html`<div><dt>제한된 권한</dt><dd>${lost.map(permissionWords).join(', ')}</dd></div>`}
            ${closed.length > 0 && html`
              <div><dt>쓸 수 없는 모델</dt><dd className="mono">${closed.map(({ runtimeId }) => runtimeId).join(', ')}</dd></div>
            `}
          </dl>
        </div>
      `
    }
  }
}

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
      } else if (res.error.kind === 'forbidden') {
        reconcileDeniedWhoami(startEpoch)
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
      setWsError('작업 공간 이름을 입력하세요.')
      return
    }
    const path = baseUrl === '' ? '' : workspacePath(baseUrl)
    if (path === null) {
      setWsError(WRONG_ADDRESS)
      return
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
      { id, label, ...(path === '' ? {} : { baseUrl: path }) },
    ])
    setWsLabel('')
    setWsBaseUrl('')
    pushShellToast(`작업 공간 추가됨: ${label}`, 'success')
  }

  const handleRemoveWorkspace = (id: string) => {
    if (targets.length <= 1) return
    const label = targets.find((t) => t.id === id)?.label ?? id
    registerWorkspaceTargets(targets.filter((t) => t.id !== id))
    pushShellToast(`작업 공간 제거됨: ${label}`, 'info')
  }

  return html`
    <div className="ap-acct-stack" data-testid="account-profile-tab">
      <section className="ap-card">
        <header className="ap-card-head">
          <h2 className="ap-card-title">내 프로필</h2>
          <button
            type="button"
            className="btn-ghost"
            disabled=${signingOut}
            onClick=${() => { void handleSignOut() }}
          >
            ${signingOut ? '로그아웃하는 중…' : '로그아웃'}
          </button>
        </header>

        <dl className="ap-kv-grid mono">
          ${session.displayName !== accountId && html`<div><dt>이름</dt><dd>${session.displayName}</dd></div>`}
          <div><dt>계정 ID</dt><dd><${ShortId} value=${accountId} what="계정 ID" /></dd></div>
          <div><dt>역할</dt><dd>${session.role === 'admin' ? ROLE_WORDS.admin : session.role === 'worker' ? ROLE_WORDS.member : ROLE_WORDS.player}</dd></div>
          <div><dt>이메일</dt><dd>${session.email ?? '없음'}</dd></div>
          <div><dt>로그인 방식</dt><dd data-testid="profile-sign-in">${formatIdentityProviderName(verifiedWhoami?.identityProvider ?? null)}</dd></div>
        </dl>

        ${session.role === 'worker' && html`<${OwnPermissionSet} userId=${session.accountId} />`}

        ${whoamiError && html`
          <div className="ap-inline-alert ap-inline-alert--warn" role="alert">
            지금 로그인한 계정을 서버에서 확인하지 못했습니다: ${whoamiError}
          </div>
        `}
      </section>

      <${SessionsPanel} />
      <${AppearancePanel} />
      <${MicrophonePanel} />

      <section className="ap-card">
        <header className="ap-card-head">
          <h2 className="ap-card-title">작업 공간 (${targets.length})</h2>
        </header>

        <ul className="ap-acct-list">
          ${targets.map((target) => {
            const active = target.id === activeWs
            return html`
              <li key=${target.id} className="ap-acct-row" data-ws-row=${target.id}>
                <div>
                  <strong>${target.label}</strong>
                  <div className="mono ap-muted">${workspaceAddress(target.baseUrl)}</div>
                </div>
                <div className="ap-acct-actions">
                  ${active
                    ? html`<strong>사용 중</strong>`
                    : html`
                      <button
                        type="button"
                        className="btn-ghost"
                        onClick=${() => {
                          if (selectWorkspace(target.id)) {
                            pushShellToast(`작업 공간 전환: ${target.label}`, 'info')
                            void startObserverStream()
                          }
                        }}
                      >
                        전환
                      </button>
                    `}
                  ${targets.length > 1 && target.id !== 'default' && html`
                    <button
                      type="button"
                      className="btn-ghost"
                      onClick=${() => handleRemoveWorkspace(target.id)}
                    >
                      제거
                    </button>
                  `}
                </div>
              </li>
            `
          })}
        </ul>

        <form className="ap-form-row" onSubmit=${handleAddWorkspace}>
          <label className="ap-field">
            <span>작업 공간 이름</span>
            <input
              type="text"
              className="ap-input"
              placeholder="예: 스테이징 MASC"
              value=${wsLabel}
              onInput=${(e: SyntheticEvent) => setWsLabel((e.currentTarget as HTMLInputElement).value)}
            />
          </label>
          <label className="ap-field ap-field--grow">
            <span>이 사이트 안의 주소 (선택)</span>
            <input
              type="text"
              className="ap-input mono"
              placeholder="/workspace-b"
              value=${wsBaseUrl}
              onInput=${(e: SyntheticEvent) => setWsBaseUrl((e.currentTarget as HTMLInputElement).value)}
            />
          </label>
          <button type="submit" className="btn-ghost">작업 공간 추가</button>
        </form>
        ${wsError && html`<div className="ap-inline-alert ap-inline-alert--err" role="alert">${wsError}</div>`}
      </section>
    </div>
  `
}
