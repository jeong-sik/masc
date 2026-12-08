/**
 * Unified `/account` Workspace (Proposal A+ Operator Identity & Workspace Access Surface).
 *
 * Exhaustively handles all 5 closed `AuthSession` states:
 * - `probing`: session boot status
 * - `signed_out`: Google OIDC / GitHub OAuth sign-in gate + loopback Local Operator key sign-in (`POST /api/v1/auth/local-login`)
 * - `signed_in`: Profile & Sessions, Personal Access Tokens (Admin/Worker), and Admin-only Members/Permission Sets/Invites/Allowlist/Activity Log
 * - `account_changed`: cross-tab session-switch safety guard (sends zero mutations until reloaded)
 * - `unavailable`: explicit error & retry bootstrap
 */

import { html } from '../../lib/html'
import { type ReactElement, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import {
  authSession,
  bootstrapAuthSession,
  canAccessMemberWorkspace,
  localOperatorLogin,
  sessionEpoch,
  type AuthSession,
} from '../../core/auth'
import { startObserverStream } from '../../core/observer'
import { isMobileViewport, pushShellToast } from '../../shell/shell-state'
import type { WorkspaceViewProps } from '../types'
import { AllowlistTab } from './allowlist-tab'
import { ChangesTab } from './changes-tab'
import { InvitesTab } from './invites-tab'
import { MembersTab } from './members-tab'
import { PatsTab } from './pats-tab'
import { PermissionSetsTab } from './permission-sets-tab'
import { ProfileSessionsTab } from './profile-tab'
import { ROUTE } from '../../routes/paths'

const ADMIN_TABS = new Set(['members', 'permission-sets', 'invites', 'allowlist', 'changes'])

function ProviderSeparationNote({ onNavigate }: { readonly onNavigate: (path: string) => void }): ReactElement {
  return html`
    <p
      className="ap-muted"
      role="note"
      data-testid="account-provider-callout"
      style=${{
        margin: 0,
        display: 'flex',
        alignItems: 'center',
        gap: 'var(--sp-2)',
        flexWrap: 'wrap',
        fontSize: 'var(--fs-12)',
      }}
    >
      <span>운영자 계정과 워크스페이스 접근을 관리해요. LLM Provider 키는</span>
      <button
        type="button"
        onClick=${() => onNavigate(ROUTE.runtimeQuotas)}
        style=${{
          padding: 0,
          border: 'none',
          background: 'transparent',
          color: 'var(--info-fg)',
          fontSize: 'var(--fs-12)',
          fontWeight: 500,
          textDecoration: 'underline',
          textUnderlineOffset: '2px',
          cursor: 'pointer',
        }}
      >
        Runtime → Quotas
      </button>
      <span>에서 관리해요.</span>
    </p>
  `
}

function SignInGate({
  session,
}: {
  readonly session: Extract<AuthSession, { readonly kind: 'signed_out' }>
}): ReactElement {
  const { google, github, local_operator: localOperator } = session.authMethods
  const hasOAuth = google || github
  const noneAvailable = !hasOAuth && !localOperator
  const [operatorKey, setOperatorKey] = useState('')
  const [loginError, setLoginError] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState(false)
  const submittingRef = useRef(false)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const handleLocalLogin = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (submittingRef.current) return
    submittingRef.current = true
    setLoginError(null)
    setSubmitting(true)
    try {
      const result = await localOperatorLogin(operatorKey)
      if (!mountedRef.current) return
      if (result.ok) {
        setOperatorKey('')
        pushShellToast('로컬 오퍼레이터 세션으로 로그인되었습니다.', 'success')
        void startObserverStream()
      } else {
        setLoginError(result.error)
        pushShellToast(`로그인 실패: ${result.error}`, 'error')
      }
    } finally {
      submittingRef.current = false
      if (mountedRef.current) setSubmitting(false)
    }
  }

  return html`
    <section className="ap-card ap-signin-gate" data-testid="account-signin-gate">
      <header className="ap-card-head">
        <div>
          <span className="ap-eyebrow">OPERATOR SIGN IN</span>
          <h2 className="ap-card-title">MASC 로그인</h2>
          <p className="ap-card-sub">
            이 워크스페이스의 Keeper 를 보고 다루려면 로그인해 주세요.
          </p>
        </div>
      </header>

      <div className="ap-signin-actions">
        ${hasOAuth && html`
          <a
            href="/?return_to=%2Fdashboard%23account"
            className="btn-primary ap-signin-btn"
            data-testid="account-oauth-signin-link"
            data-oauth-providers=${[google ? 'google' : '', github ? 'github' : ''].filter(Boolean).join(',')}
          >
            ${google && github
              ? '로그인하러 가기 (Google / GitHub)'
              : google
                ? 'Google OIDC 로 로그인하러 가기'
                : 'GitHub OAuth 로 로그인하러 가기'}
          </a>
          <p className="ap-muted">
            서버 로그인 페이지(<code>/</code>)로 이동해요. 엄격한 CSP 때문에 OAuth 폼은 그 페이지에서만 보낼 수 있고, 로그인하면 <code>/dashboard#account</code> 로 돌아와요.
          </p>
        `}

        ${localOperator && html`
          <p className="ap-muted" data-testid="local-operator-login-hint">
            이 서버를 돌리는 컴퓨터의 터미널에서 <code>masc dashboard</code> 를 실행하면
            로그인된 채로 이 화면이 열려요. 아니면 워크스페이스의
            <code>.masc/auth/local-operator.key</code> 파일 내용을 아래에 붙여 넣어요.
          </p>
          <form
            className="ap-form-row"
            data-testid="local-operator-login-form"
            onSubmit=${(e: SyntheticEvent) => { void handleLocalLogin(e) }}
          >
            <label className="ap-field ap-field--grow">
              <span>로컬 오퍼레이터 키</span>
              <input
                type="password"
                className="ap-input mono"
                autoComplete="current-password"
                placeholder=".masc/auth/local-operator.key 파일 내용"
                value=${operatorKey}
                disabled=${submitting}
                onInput=${(e: SyntheticEvent) => {
                  setOperatorKey((e.currentTarget as HTMLInputElement).value)
                  if (loginError) setLoginError(null)
                }}
              />
            </label>
            <button type="submit" className="btn-primary" disabled=${submitting}>
              ${submitting ? '로그인하는 중…' : '로컬 오퍼레이터로 로그인'}
            </button>
          </form>
          ${loginError && html`
            <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="local-operator-login-error">
              ${loginError}
            </div>
          `}
        `}

        ${noneAvailable && html`
          <div className="ap-inline-alert ap-inline-alert--warn" role="alert">
            이 서버의 <code>/health</code> capabilities 에 켜진 로그인 방법(Google OIDC, GitHub OAuth, Local Operator)이 없어요.
          </div>
        `}
      </div>
    </section>
  `
}

export function AccountWorkspace(props: WorkspaceViewProps): ReactElement {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const mobile = isMobileViewport.value
  const activeTab = props.subroute || 'profile'

  return html`
    <div className="ap-workspace ap-account-workspace" data-testid="account-workspace">
      <header className="ap-workspace-head">
        <span className="ap-eyebrow">SYSTEM · OPERATOR IDENTITY</span>
        <h1 className="ap-workspace-title">계정과 워크스페이스 접근</h1>
        <${ProviderSeparationNote} onNavigate=${props.onNavigate} />
      </header>

      ${session.kind === 'probing' && html`
        <section className="ap-card" role="status">
          <p className="ap-muted">인증 및 서버 상태를 확인하는 중…</p>
        </section>
      `}

      ${session.kind === 'unavailable' && html`
        <section className="ap-card" role="alert" data-testid="account-unavailable">
          <h2 className="ap-card-title">서버에 연결할 수 없어요</h2>
          <p className="ap-muted">${session.reason}</p>
          <button
            type="button"
            className="btn-primary"
            onClick=${() => { void bootstrapAuthSession().then(() => startObserverStream()) }}
          >
            다시 연결
          </button>
        </section>
      `}

      ${session.kind === 'account_changed' && html`
        <section className="ap-card ap-inline-panel--err" role="alert" data-testid="account-changed-banner">
          <h2 className="ap-card-title">다른 탭에서 계정이 변경되었습니다</h2>
          <p className="ap-card-sub">
            이전 계정(<code className="mono">${session.previousAccountId ?? '없음'}</code>)에서
            새 계정(<code className="mono">${session.nextAccountId ?? '로그아웃'}</code>)(으)로 세션이 바뀌었습니다.
            오동작 방지를 위해 이 탭의 모든 변경 요청이 중단되었습니다.
          </p>
          <button
            type="button"
            className="btn-primary"
            onClick=${() => { void bootstrapAuthSession().then(() => startObserverStream()) }}
          >
            현재 세션 다시 불러오기
          </button>
        </section>
      `}

      ${session.kind === 'signed_out' && html`
        <${SignInGate} session=${session} />
      `}

      ${session.kind === 'signed_in' && (() => {
        const isAdmin = session.role === 'admin'
        const isMember = canAccessMemberWorkspace(session)
        const isAdminTab = ADMIN_TABS.has(activeTab)
        return html`
          ${mobile && html`
            <div className="ap-acct-tabs" role="tablist" aria-label="계정 섹션">
              ${([
                { id: 'profile', label: 'Profile & Sessions', requires: 'public' as const },
                { id: 'pats', label: 'Personal Access Tokens', requires: 'member' as const },
                { id: 'members', label: 'Members', requires: 'admin' as const },
                { id: 'permission-sets', label: 'Permission Sets', requires: 'admin' as const },
                { id: 'invites', label: 'Invites', requires: 'admin' as const },
                { id: 'allowlist', label: 'Allowlist', requires: 'admin' as const },
                { id: 'changes', label: '활동 기록', requires: 'admin' as const },
              ]).map((tab) => {
                const locked = (tab.requires === 'admin' && !isAdmin) || (tab.requires === 'member' && !isMember)
                return html`
                  <button
                    key=${tab.id}
                    type="button"
                    role="tab"
                    aria-selected=${activeTab === tab.id ? 'true' : 'false'}
                    className=${`ap-acct-tab${activeTab === tab.id ? ' is-active' : ''}${locked ? ' is-locked' : ''}`}
                    data-rbac-locked=${locked ? 'true' : undefined}
                    onClick=${() => props.onNavigate(`${ROUTE.account}/${tab.id}`)}
                  >
                    <span>${tab.label}</span>
                    ${locked && html`<span className="ap-acct-lock" aria-label="권한 제한">🔒</span>`}
                  </button>
                `
              })}
            </div>
          `}

          ${isAdminTab && !isAdmin
            ? html`
                <section className="ap-card" role="status" data-testid="account-admin-locked">
                  <h2 className="ap-card-title">관리자 전용 영역</h2>
                  <p className="ap-muted">
                    현재 역할(<code className="mono">${session.role}</code>)은 <strong>${activeTab}</strong> 관리 권한이 없습니다.
                    권한 없는 API 요청은 전송하지 않습니다.
                  </p>
                  <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.accountProfile)}>
                    Profile로 돌아가기
                  </button>
                </section>
              `
            : activeTab === 'pats' && !isMember
              ? html`
                  <section className="ap-card" role="status" data-testid="account-role-restricted">
                    <h2 className="ap-card-title">멤버 전용 영역</h2>
                    <p className="ap-muted">
                      현재 역할(<code className="mono">${session.role}</code>)은 Personal Access Token을 관리할 수 없습니다.
                    </p>
                    <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.accountProfile)}>
                      Profile로 돌아가기
                    </button>
                  </section>
                `
              : activeTab === 'pats'
                ? html`<${PatsTab} key=${epoch} />`
                : activeTab === 'members'
                  ? html`<${MembersTab} key=${epoch} />`
                  : activeTab === 'permission-sets'
                    ? html`<${PermissionSetsTab} key=${epoch} />`
                    : activeTab === 'invites'
                    ? html`<${InvitesTab} key=${epoch} />`
                    : activeTab === 'allowlist'
                      ? html`<${AllowlistTab} key=${epoch} />`
                      : activeTab === 'changes'
                        ? html`<${ChangesTab} key=${epoch} />`
                        : html`<${ProfileSessionsTab} key=${epoch} session=${session} />`}
        `
      })()}
    </div>
  `
}

export default AccountWorkspace
