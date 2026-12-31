/**
 * Unified `/account` Workspace (Proposal A+ Operator Identity & Workspace Access Surface).
 *
 * Handles the closed `AuthSession` states:
 * - `probing`: session boot status
 * - `signed_out`: Google OIDC / GitHub OAuth sign-in gate + loopback Local Operator key sign-in (`POST /api/v1/auth/local-login`)
 * - `signed_in`: Profile & Sessions, Personal Access Tokens and Model Accounts (Admin/Worker), Slack links (everyone), and Admin-only Members/Sign-ins & Tokens/Permission Sets/Invites/Allowlist/Access Changes
 * - `account_changed`: cross-tab session-switch safety guard (sends zero mutations until reloaded)
 * - `access_denied`: verify the workspace permission again or leave the browser session
 * - `unavailable`: explicit error & retry bootstrap
 */

import '../../styles/features/account-surface.css'
import { html } from '../../lib/html'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { NAV_ACCESS_COPY, NAV_SUBTAB_COPY, NAV_TRUNK_COPY, currentUiLang, resolveCopy } from '../../lib/copy'
import { ACCOUNT_SUBROUTES, WORKSPACE_NAV_BY_ID, isRouteLockedForSession, isSubtabActive } from '../../routes/router'
import { ShellIcon } from '../../shell/icons'
import { AccessDenied } from '../../shell/access-denied'
import '../../shell/shell-ux.css'
import { type ReactElement, useEffect, useRef, useState, type SyntheticEvent } from 'react'
import {
  authSession,
  bootstrapAuthSession,
  canAccessMemberWorkspace,
  localOperatorLogin,
  sessionEpoch,
  workspacePrefix,
  type AuthSession,
} from '../../core/auth'
import { startObserverStream } from '../../core/observer'
import { pushShellToast } from '../../shell/shell-state'
import { keepScreenForSignIn } from '../../shell/sign-in-return'
import type { WorkspaceViewProps } from '../types'
import { AllowlistTab } from './allowlist-tab'
import { ChangesTab } from './changes-tab'
import { CredentialsTab } from './credentials-tab'
import { InvitesTab } from './invites-tab'
import { MembersTab } from './members-tab'
import { PatsTab } from './pats-tab'
import { PermissionSetsTab } from './permission-sets-tab'
import { ProfileSessionsTab } from './profile-tab'
import { ProviderAccountsTab } from './provider-accounts-tab'
import { SlackLinksTab } from './slack-links-tab'
import { ROUTE } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'

const accountGroups = WORKSPACE_NAV_BY_ID.account.subtabs

function AccountL2Bar({
  activeTab,
  session,
  onNavigate,
}: {
  readonly activeTab: string
  readonly session: Extract<AuthSession, { readonly kind: 'signed_in' }>
  readonly onNavigate: (path: string) => void
}): ReactElement | null {
  const lang = currentUiLang()
  const group = accountGroups.find((tab) => isSubtabActive(tab, activeTab))
  const segmentIds = group?.activeSubroutes ?? []
  if (segmentIds.length <= 1) return null
  if (group?.access === 'admin' && session.role !== 'admin') return null

  const options = segmentIds
    .map((id) => ACCOUNT_SUBROUTES.find((item) => item.id === id))
    .filter((item): item is NonNullable<typeof item> => item !== undefined)
    .map((item) => {
      const locked = isRouteLockedForSession(item.access, session)
      const reason = resolveCopy(item.access === 'admin' ? NAV_ACCESS_COPY.adminOnly : NAV_ACCESS_COPY.memberOnly, lang)
      const label = resolveCopy(item.labelCopy, lang)
      return {
        value: item.id,
        label,
        disabled: locked,
        icon: locked
          ? html`<span className="ap-l2-seg-lock" aria-hidden="true"><${ShellIcon} name="lock" size=${11} /></span>`
          : undefined,
        title: locked ? `${label} (${reason})` : undefined,
        testId: `account-l2-${item.id}`,
      }
    })

  return html`
    <div className="ap-l2-bar" data-testid="account-l2-bar">
      <${SegmentedControl}
        ariaLabel=${resolveCopy(group?.labelCopy ?? NAV_TRUNK_COPY.account, lang)}
        value=${activeTab}
        options=${options}
        onChange=${(nextId: string) => {
          const target = ACCOUNT_SUBROUTES.find((item) => item.id === nextId)
          if (!target || isRouteLockedForSession(target.access, authSession.peek())) return
          onNavigate(target.path)
        }}
      />
    </div>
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
  const mount = workspacePrefix()
  const [operatorKey, setOperatorKey] = useState('')
  const [loginError, setLoginError] = useState<string | null>(null)
  const [submitting, setSubmitting] = useState<'login' | 'recheck' | null>(null)
  const submittingRef = useRef(false)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  const recheckLogin = async () => {
    if (submittingRef.current) return
    submittingRef.current = true
    setSubmitting('recheck')
    setLoginError(null)
    try {
      const next = await bootstrapAuthSession()
      if (mountedRef.current && next.kind === 'signed_out') setLoginError('아직 이 작업 공간의 로그인을 확인할 수 없습니다.')
    } finally {
      submittingRef.current = false
      if (mountedRef.current) setSubmitting(null)
    }
  }

  const handleLocalLogin = async (event: SyntheticEvent) => {
    event.preventDefault()
    if (submittingRef.current) return
    submittingRef.current = true
    setLoginError(null)
    setSubmitting('login')
    try {
      const result = await localOperatorLogin(operatorKey)
      if (!mountedRef.current) return
      if (result.ok) {
        setOperatorKey('')
        pushShellToast('로컬 운영자 세션으로 로그인되었습니다.', 'success')
        void startObserverStream()
      } else {
        setLoginError(result.error)
        pushShellToast(`로그인 실패: ${result.error}`, 'error')
      }
    } finally {
      submittingRef.current = false
      if (mountedRef.current) setSubmitting(null)
    }
  }

  return html`
    <section className="ap-card ap-signin-gate" data-testid="account-signin-gate">
      <header className="ap-card-head">
        <div>
          <span className="ap-eyebrow">운영자 로그인</span>
          <h2 className="ap-card-title">MASC 로그인</h2>
          <p className="ap-card-sub">
            이 작업 공간의 Keeper를 보고 다루려면 로그인해 주세요.
          </p>
        </div>
      </header>

      <div className="ap-signin-actions">
        ${hasOAuth && mount && html`
          <p className="ap-muted">
            <code>${mount}</code> 작업 공간에 로그인하려면 운영자가 안내한 주소를 새 탭에서 여세요.
            로그인한 뒤 여기에서 다시 확인하세요.
          </p>
          <button type="button" className="btn-primary" disabled=${submitting !== null}
            onClick=${() => { void recheckLogin() }}>${submitting === 'recheck' ? '확인 중…' : '로그인 다시 확인'}</button>
        `}
        ${hasOAuth && !mount && html`
          <a
            href="/?return_to=%2Fdashboard%23%2Faccount"
            className="btn-primary ap-signin-btn"
            data-testid="account-oauth-signin-link"
            data-oauth-providers=${[google ? 'google' : '', github ? 'github' : ''].filter(Boolean).join(',')}
            onClick=${keepScreenForSignIn}
          >
            ${google && github
              ? '로그인하러 가기 (Google / GitHub)'
              : google
                ? 'Google OIDC로 로그인하러 가기'
                : 'GitHub OAuth로 로그인하러 가기'}
          </a>
        `}

        ${localOperator && html`
          <p className="ap-muted" data-testid="local-operator-login-hint">
            이 서버를 돌리는 컴퓨터의 터미널에서 <code>masc dashboard</code>를 실행하면
            로그인된 채로 이 화면이 열립니다. 아니면 작업 공간의
            <code>.masc/auth/local-operator.key</code> 파일 내용을 아래에 붙여 넣으세요.
          </p>
          <form
            className="ap-form-row"
            data-testid="local-operator-login-form"
            onSubmit=${(e: SyntheticEvent) => { void handleLocalLogin(e) }}
          >
            <label className="ap-field ap-field--grow">
              <span>로컬 운영자 키</span>
              <input
                type="password"
                className="ap-input mono"
                autoComplete="current-password"
                placeholder=".masc/auth/local-operator.key 파일 내용"
                value=${operatorKey}
                disabled=${submitting !== null}
                onInput=${(e: SyntheticEvent) => {
                  setOperatorKey((e.currentTarget as HTMLInputElement).value)
                  if (loginError) setLoginError(null)
                }}
              />
            </label>
            <button type="submit" className="btn-primary" disabled=${submitting !== null}>
              ${submitting === 'login' ? '로그인하는 중…' : '로컬 운영자로 로그인'}
            </button>
          </form>
        `}
        ${loginError && html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="local-operator-login-error">
            ${loginError}
          </div>
        `}

        ${noneAvailable && html`
          <div className="ap-inline-alert ap-inline-alert--warn" role="alert">
            이 서버에 활성화된 로그인 방법(Google OIDC, GitHub OAuth, 로컬 운영자)이 없습니다.
          </div>
        `}
      </div>
    </section>
  `
}

export function AccountWorkspace(props: WorkspaceViewProps): ReactElement {
  const session = authSession.value
  const epoch = sessionEpoch.value
  const activeTab = props.subroute || 'profile'
  const activeSection = ACCOUNT_SUBROUTES.find(tab => tab.id === activeTab)
  const lang = currentUiLang()

  if (session.kind === 'access_denied') return html`<${AccessDenied} key=${epoch} />`
  return html`
    <div className="ap-workspace ap-account-workspace" data-testid="account-workspace">
      ${session.kind === 'signed_in'
        ? html`<h1 className="sr-only">${resolveCopy(activeSection?.labelCopy ?? NAV_TRUNK_COPY.account)}</h1>`
        : html`<h1 className="ap-workspace-title">${resolveCopy(NAV_SUBTAB_COPY['account-profile'])}</h1>`}

      ${session.kind === 'probing' && html`
        <section className="ap-card" role="status">
          <p className="ap-muted">인증 및 서버 상태를 확인하는 중…</p>
        </section>
      `}

      ${session.kind === 'unavailable' && html`
        <section className="ap-card" data-testid="account-unavailable">
          <div role="alert">
            <h2 className="ap-card-title">서버에 연결할 수 없습니다</h2>
            <p className="ap-muted">${session.reason}</p>
          </div>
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
        <section className="ap-card ap-inline-panel--err" data-testid="account-changed-banner">
          <div role="alert">
            <h2 className="ap-card-title">다른 탭에서 계정이 변경되었습니다</h2>
            <p className="ap-card-sub">
              이전 계정(<code className="mono">${session.previousAccountId ?? '없음'}</code>)에서
              새 계정(<code className="mono">${session.nextAccountId}</code>)(으)로 세션이 바뀌었습니다.
              오동작 방지를 위해 이 탭의 모든 변경 요청이 중단되었습니다.
            </p>
          </div>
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
        const isAdminTab = activeSection?.access === 'admin'
        return html`
          <${AccountL2Bar} activeTab=${activeTab} session=${session} onNavigate=${props.onNavigate} />
          <div className="ap-tab-body">
          ${isAdminTab && !isAdmin
            ? html`
                <section className="ap-card" role="status" data-testid="account-admin-locked">
                  <h2 className="ap-card-title">관리자 전용 영역</h2>
                  <p className="ap-muted">
                    현재 역할(<code className="mono">${session.role}</code>)은 <strong>${resolveCopy(activeSection.labelCopy, lang)}</strong> 관리 권한이 없습니다.
                    권한 없는 API 요청은 전송하지 않습니다.
                  </p>
                  <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.accountProfile)}>
                    ${openScreenLabel(ROUTE.accountProfile)}
                  </button>
                </section>
              `
            : activeSection?.access === 'member' && !isMember
              ? html`
                  <section className="ap-card" role="status" data-testid="account-role-restricted">
                    <h2 className="ap-card-title">구성원 전용 영역</h2>
                    <p className="ap-muted">
                      현재 역할(<code className="mono">${session.role}</code>)은 <strong>${resolveCopy(activeSection.labelCopy, lang)}</strong> 화면을 쓸 수 없습니다.
                    </p>
                    <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.accountProfile)}>
                      ${openScreenLabel(ROUTE.accountProfile)}
                    </button>
                  </section>
                `
              : activeTab === 'pats'
                ? html`<${PatsTab} key=${epoch} />`
                : activeTab === 'providers'
                  ? html`<${ProviderAccountsTab} key=${epoch} onNavigate=${props.onNavigate} />`
                : activeTab === 'slack'
                  ? html`<${SlackLinksTab} key=${epoch} />`
                : activeTab === 'members'
                  ? html`<${MembersTab} key=${epoch} />`
                : activeTab === 'credentials'
                  ? html`<${CredentialsTab} key=${epoch} />`
                  : activeTab === 'permission-sets'
                    ? html`<${PermissionSetsTab} key=${epoch} />`
                    : activeTab === 'invites'
                    ? html`<${InvitesTab} key=${epoch} />`
                    : activeTab === 'allowlist'
                      ? html`<${AllowlistTab} key=${epoch} />`
                      : activeTab === 'changes'
                        ? html`<${ChangesTab} key=${epoch} />`
                        : html`<${ProfileSessionsTab} key=${epoch} session=${session} />`}
          </div>
        `
      })()}
    </div>
  `
}
