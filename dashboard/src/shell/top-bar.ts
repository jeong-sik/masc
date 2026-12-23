/**
 * Slim Proposal A+ Top Bar (`50px`).
 *
 * Left:   Vercel-style Account & Workspace Switcher (`[Avatar · @principal (role) / Workspace ▾]`)
 *         — zero conflation with LLM Providers; workspace switch calls `selectWorkspace()` (bumps `sessionEpoch`).
 * Center: L1 Sub-Tabs (a workspace's sub-tabs, or a Keeper's entity tabs) + Global `[24h | 7d | 30d]` Time-Window Pill
 *         (visible on telemetry routes `/pulse`, `/runtime/*`, `/knowledge/memory`, `/work/candle`).
 * Right:  TUI Top Rail parity pills: `[⌘K]`, honest Provenance pill (`● LIVE SSE | ◐ SYNCED | ○ SNAPSHOT | STREAM_GAP`
 *         with a connection and build-source popover, in place of a permanent amber top banner), `[Inbox (N)]`,
 *         `[Queue&Ctx]`, `[I Incidents]`, `[알림 (N)]` (Board·Task verdict·Ask answer·schedule events).
 */

import { html } from '../lib/html'
import {
  Fragment,
  type ReactElement,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type SyntheticEvent,
} from 'react'
import {
  activeWorkspaceId,
  authSession,
  bootstrapAuthSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  selectWorkspace,
  sessionEpoch,
  workspaceTargets,
  type AuthSession,
} from '../core/auth'
import {
  observerConnected,
  observerLastEventId,
  resolveObserverEndpoint,
  startObserverStream,
  viewProvenance,
  type ViewProvenance,
} from '../core/observer'
import { TIME_WINDOWS, setTimeWindow, timeWindow } from '../core/time-window'
import { apiMutate } from '../core/transport'
import { focusNavigationControl } from '../lib/keyboard'
import { KEEPER_SEGMENT_COPY, NAV_ACCESS_COPY, currentUiLang, resolveCopy } from '../lib/copy'
import {
  KEEPER_NAV_GROUPS,
  WORKSPACE_NAV_BY_ID,
  currentRoute,
  evaluateRouteAccess,
  isKeeperDetail,
  isRouteLockedForSession,
  isSubtabActive,
  keeperNavGroupOf,
  navigate,
  parseKeeperEntityTab,
  resolveSubtabTargetPath,
  routeAddress,
} from '../routes/router'
import './shell-ux.css'
import { PopoverMenu } from '../components/primitives/popover-menu'
import { SegmentedControl } from '../components/primitives/segmented-control'
import { preloadWorkspaceSubroute } from '../workspaces/registry'
import { LaneAddonCategoryTitled } from './lane-addon-category-glyph'
import { laneAddonMenu } from './lane-addon-menu'
import { ServerBootPill } from './server-boot-view'
import { ShellIcon } from './icons'
import {
  activeOverlay,
  buildConnectionInfo,
  diskPressureSummary,
  formatInboxBadge,
  formatInboxPendingCount,
  formatSourceIdentity,
  inboxPendingCount,
  inboxUncheckedSources,
  isMobileViewport,
  isPhoneOnItsSide,
  keeperBarSlot,
  openCommandPalette,
  probeBuildConnectionInfo,
  pushShellToast,
  shortcutHelpOpen,
  toggleIncidentsOverlay,
  toggleNotificationsOverlay,
  toggleQueueContextOverlay,
  toggleShortcutHelp,
  unreadIncidentCount,
} from './shell-state'
import { formatNotificationBadge } from './notifications/model'
import { unreadNotificationCount } from './notifications/store'

function isOpaquePrincipalId(value: string): boolean {
  return value === 'local_operator' || /^[0-9a-f]{16,64}$/i.test(value)
}

function principalLabel(session: AuthSession): {
  readonly avatar: string
  readonly name: string
  readonly roleBadge: string | null
} {
  switch (session.kind) {
    case 'probing':
      return { avatar: '…', name: 'Checking session', roleBadge: null }
    case 'signed_out':
      return { avatar: '?', name: 'Sign In', roleBadge: null }
    case 'signed_in': {
      const cleaned = session.displayName.trim() || session.accountId
      const roleBadge = session.role === 'admin'
        ? 'Admin'
        : session.role === 'worker'
          ? 'Worker'
          : 'Player'
      if (isOpaquePrincipalId(cleaned)) {
        const name = session.role === 'admin'
          ? 'Operator'
          : session.role === 'worker'
            ? 'Worker'
            : 'Player'
        const avatar = session.role === 'admin' ? 'OP' : session.role === 'worker' ? 'WK' : 'PL'
        return { avatar, name, roleBadge: session.role === 'admin' ? 'Admin' : null }
      }
      const avatar = cleaned.replace(/[^a-zA-Z0-9]/g, '').slice(0, 2).toUpperCase() || 'AC'
      return { avatar, name: `@${cleaned}`, roleBadge }
    }
    case 'account_changed':
      return { avatar: '⇄', name: 'Account Changed', roleBadge: 'Reload' }
    case 'unavailable':
      return { avatar: '×', name: 'Offline', roleBadge: null }
  }
}

function effectiveProvenance(
  liveProv: ViewProvenance,
  connected: boolean,
  routeDefault: Exclude<ViewProvenance, 'STREAM_GAP'>,
): ViewProvenance {
  if (liveProv === 'STREAM_GAP') return 'STREAM_GAP'
  if (routeDefault === 'SNAPSHOT') return 'SNAPSHOT'
  if (routeDefault === 'LIVE SSE') {
    return connected ? 'LIVE SSE' : 'SNAPSHOT'
  }
  return connected ? 'SYNCED' : 'SNAPSHOT'
}

function provenanceMeta(prov: ViewProvenance): {
  readonly glyph: string
  readonly tone: 'live' | 'synced' | 'snapshot' | 'gap'
} {
  switch (prov) {
    case 'LIVE SSE':
      return { glyph: '●', tone: 'live' }
    case 'SYNCED':
      return { glyph: '◐', tone: 'synced' }
    case 'SNAPSHOT':
      return { glyph: '○', tone: 'snapshot' }
    case 'STREAM_GAP':
      return { glyph: '⚠', tone: 'gap' }
  }
}

function AccountWorkspaceSwitcher(): ReactElement {
  const [open, setOpen] = useState(false)
  const [signingOut, setSigningOut] = useState(false)
  const wrapRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)

  const session = authSession.value
  const targets = workspaceTargets.value
  const activeWsId = activeWorkspaceId.value
  const activeWs = targets.find((t) => t.id === activeWsId) ?? targets[0]
  const principal = principalLabel(session)

  useEffect(() => {
    if (!open) return
    const onOutside = (event: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(event.target as Node)) {
        setOpen(false)
      }
    }
    const onKey = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) {
          return
        }
        event.preventDefault()
        event.stopPropagation()
        setOpen(false)
        triggerRef.current?.focus?.()
      }
    }
    document.addEventListener('mousedown', onOutside)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onOutside)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

  const handleSignOut = async () => {
    if (signingOut) return
    setSigningOut(true)
    try {
      const res = await apiMutate('POST', '/auth/logout')
      if (!res.ok && res.error.kind !== 'unauthorized') {
        pushShellToast(`로그아웃 실패: ${res.error.message}`, 'error')
      } else {
        pushShellToast('로그아웃되었습니다.', 'info')
        await bootstrapAuthSession()
        setOpen(false)
        navigate(ROUTE.account)
      }
    } finally {
      setSigningOut(false)
    }
  }

  const showWorkspaceInTrigger = targets.length > 1 || Boolean(activeWs?.baseUrl)
  const triggerTitle = session.kind === 'signed_in' && isOpaquePrincipalId(session.displayName.trim() || session.accountId)
    ? `${principal.name} (${session.accountId}) / ${activeWs?.label ?? activeWsId}`
    : `${principal.name} / ${activeWs?.label ?? activeWsId}`

  return html`
    <div className="ap-switcher-wrap" ref=${wrapRef}>
      <button
        ref=${triggerRef}
        type="button"
        className="ap-switcher-trigger"
        aria-haspopup="menu"
        aria-expanded=${open ? 'true' : 'false'}
        aria-label="계정 및 워크스페이스 전환"
        title=${triggerTitle}
        data-testid="account-workspace-switcher"
        onClick=${() => setOpen((v) => !v)}
      >
        <span className="ap-switcher-avatar" aria-hidden="true">${principal.avatar}</span>
        <span className="ap-switcher-principal">${principal.name}</span>
        ${principal.roleBadge && html`
          <span className="ap-switcher-role">${principal.roleBadge}</span>
        `}
        ${showWorkspaceInTrigger && html`
          <span className="ap-switcher-sep" aria-hidden="true">/</span>
          <span className="ap-switcher-ws">${activeWs?.label ?? activeWsId}</span>
        `}
        <${ShellIcon} name="chevron" size=${13} />
      </button>

      ${open && html`
        <div className="ap-popover ap-switcher-menu" role="menu" aria-label="계정 및 워크스페이스">
          <div className="ap-popover-section">
            <div className="ap-popover-eyebrow">OPERATOR IDENTITY</div>
            ${session.kind === 'signed_in' && html`
              <div className="ap-switcher-identity-row">
                <div>
                  <div className="ap-switcher-id-name">${session.displayName}</div>
                  <div className="ap-switcher-id-sub mono">${session.accountId} · ${session.role}</div>
                </div>
                <button
                  type="button"
                  className="btn-ghost"
                  disabled=${signingOut}
                  onClick=${() => { void handleSignOut() }}
                >
                  ${signingOut ? 'Signing out…' : 'Sign out'}
                </button>
              </div>
              <div className="ap-popover-links">
                <button
                  type="button"
                  className="ap-popover-item"
                  role="menuitem"
                  onClick=${() => { setOpen(false); navigate(ROUTE.accountProfile) }}
                >
                  Profile & Sessions
                </button>
                ${canAccessMemberWorkspace(session) && html`
                  <button
                    type="button"
                    className="ap-popover-item"
                    role="menuitem"
                    onClick=${() => { setOpen(false); navigate(ROUTE.accountPats) }}
                  >
                    Personal Access Tokens (PATs)
                  </button>
                `}
              </div>
            `}

            ${session.kind === 'signed_out' && (session.authMethods.google || session.authMethods.github) && html`
              <div className="ap-switcher-oauth">
                <a href="/" className="btn-primary ap-w-full" data-testid="switcher-signin-link">
                  Sign In (${[
                    session.authMethods.google ? 'Google' : '',
                    session.authMethods.github ? 'GitHub' : '',
                  ].filter(Boolean).join(' / ')})
                </a>
              </div>
            `}

            ${session.kind === 'signed_out' && session.authMethods.local_operator && html`
              <div className="ap-switcher-oauth">
                <button
                  type="button"
                  className="btn-ghost ap-w-full"
                  data-testid="switcher-local-login-btn"
                  onClick=${() => { setOpen(false); navigate(ROUTE.account) }}
                >
                  Local Operator Sign-In →
                </button>
              </div>
            `}

            ${session.kind === 'account_changed' && html`
              <div className="ap-switcher-notice">
                다른 탭에서 계정이 변경되었습니다.
                <button
                  type="button"
                  className="btn-primary"
                  onClick=${() => {
                    setOpen(false)
                    void bootstrapAuthSession().then(() => startObserverStream())
                  }}
                >
                  Reload Session
                </button>
              </div>
            `}
          </div>

          <div className="ap-popover-section">
            <div className="ap-popover-eyebrow">WORKSPACE TARGET</div>
            <div className="ap-popover-links">
              ${targets.map((target) => {
                const selected = target.id === activeWsId
                return html`
                  <button
                    key=${target.id}
                    type="button"
                    role="menuitemradio"
                    aria-checked=${selected ? 'true' : 'false'}
                    className=${`ap-popover-item${selected ? ' is-selected' : ''}`}
                    data-workspace-target=${target.id}
                    onClick=${() => {
                      const changed = selectWorkspace(target.id)
                      setOpen(false)
                      if (changed) {
                        pushShellToast(`워크스페이스 전환: ${target.label}`, 'info')
                        void startObserverStream()
                      }
                    }}
                  >
                    <span>${target.label}</span>
                    <span className="mono ap-muted">${target.baseUrl ?? target.id}</span>
                  </button>
                `
              })}
            </div>
            ${!(session.kind === 'signed_out' && session.authMethods.local_operator) && html`
              <button
                type="button"
                className="ap-popover-item ap-popover-foot-action"
                onClick=${() => { setOpen(false); navigate(ROUTE.account) }}
              >
                ${session.kind === 'signed_out'
                  ? 'Open Sign-In Gate →'
                  : 'Manage Account & Workspaces →'}
              </button>
            `}
          </div>
        </div>
      `}
    </div>
  `
}

function ProvenancePill(): ReactElement {
  const [open, setOpen] = useState(false)
  const wrapRef = useRef<HTMLDivElement>(null)
  const triggerRef = useRef<HTMLButtonElement>(null)
  const route = currentRoute.value
  const liveProv = viewProvenance.value
  const connected = observerConnected.value
  const lastEventId = observerLastEventId.value
  const session = authSession.value
  const buildInfo = buildConnectionInfo.value
  const epoch = sessionEpoch.value

  const resolved = effectiveProvenance(liveProv, connected, route.defaultProvenance)
  const meta = provenanceMeta(resolved)
  const endpoint = resolveObserverEndpoint(session)

  useEffect(() => {
    if (!open) return
    const onOutside = (event: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(event.target as Node)) {
        setOpen(false)
      }
    }
    const onKey = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) {
          return
        }
        event.preventDefault()
        event.stopPropagation()
        setOpen(false)
        triggerRef.current?.focus?.()
      }
    }
    document.addEventListener('mousedown', onOutside)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onOutside)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

  const quiet = (resolved === 'LIVE SSE' || resolved === 'SYNCED') && !buildInfo.mismatched
  const provLabel = `연결 상태: ${resolved}${buildInfo.mismatched ? ' (소스 불일치)' : ''}`
  const serverBuild = formatSourceIdentity(buildInfo.serverSourceIdentity)
  const bundleBuild = formatSourceIdentity(buildInfo.bundleSourceIdentity)

  return html`
    <div className="ap-prov-wrap" ref=${wrapRef}>
      <button
        ref=${triggerRef}
        type="button"
        className=${`ap-top-btn ap-top-btn--${meta.tone}`}
        aria-haspopup="dialog"
        aria-expanded=${open ? 'true' : 'false'}
        aria-label=${provLabel}
        title=${provLabel}
        data-testid="provenance-pill"
        data-provenance=${resolved}
        data-quiet=${quiet ? 'true' : 'false'}
        onClick=${() => {
          const next = !open
          setOpen(next)
          if (next) void probeBuildConnectionInfo({ force: true })
        }}
      >
        <span className=${`ap-prov-glyph${meta.tone === 'live' ? ' is-live' : ''}`} aria-hidden="true">
          ${meta.glyph}
        </span>
        <span className=${`ap-prov-label${quiet ? ' sr-only' : ''}`}>${resolved}</span>
        ${buildInfo.mismatched && html`
          <span className="ap-prov-drift-dot" title="서버와 대시보드 번들이 다른 소스에서 나왔습니다" aria-hidden="true">•</span>
        `}
      </button>

      ${open && html`
        <div className="ap-popover ap-prov-popover" role="dialog" aria-label="연결 및 빌드 상태">
          <div className="ap-popover-eyebrow">CONNECTION & PROVENANCE</div>
          <dl className="ap-kv-list mono">
            <div><dt>Provenance</dt><dd>${resolved}</dd></div>
            <div><dt>Observer</dt><dd>${endpoint?.url ?? 'idle'}</dd></div>
            <div><dt>Last-Event-ID</dt><dd>${lastEventId ?? '없음'}</dd></div>
            <div><dt>Session Epoch</dt><dd>${String(epoch)}</dd></div>
            <div><dt>Server Version</dt><dd>${buildInfo.version ?? '미보고'}</dd></div>
            <div><dt>Server Build</dt><dd title=${buildInfo.serverSourceIdentity ?? undefined}>${serverBuild ?? '미보고'}</dd></div>
            <div><dt>Bundle Build</dt><dd title=${buildInfo.bundleSourceIdentity ?? undefined}>${bundleBuild ?? '미보고'}</dd></div>
          </dl>
          ${buildInfo.mismatched && html`
            <div className="ap-prov-mismatch" role="status">
              서버와 대시보드 번들이 다른 소스에서 나왔습니다. 새로고침해도 같으면 scripts/install-local-build.sh 로 둘을 같은 커밋에서 다시 설치하세요.
            </div>
          `}
          <div className="ap-prov-actions">
            <button
              type="button"
              className="btn-ghost"
              onClick=${() => {
                void startObserverStream()
                void probeBuildConnectionInfo({ force: true })
              }}
            >
              <${ShellIcon} name="refresh" size=${13} />
              Reconnect SSE
            </button>
          </div>
        </div>
      `}
    </div>
  `
}

import { HOST_STORAGE_PATH, ROUTE, entityPath, keeperPath } from '../routes/paths'

function DiskPressurePill({ session }: { readonly session: AuthSession }) {
  const { level, label, detail } = diskPressureSummary.value
  if (level === 'ok') return null
  const tone = level === 'critical' || level === 'exhausted' ? 'err' : 'warn'
  const icon = html`<span aria-hidden="true">⚠</span>`
  if (!canAccessAdmin(session)) {
    return html`
      <span className=${`ap-pill ap-pill--${tone}`} role="status" title=${detail}
        data-testid="topbar-disk-pressure-pill" data-disk-level=${level}>
        ${icon}<span className="tnum">${label}</span>
      </span>
    `
  }
  return html`
    <button type="button" className=${`ap-top-btn ap-top-btn--${tone}`}
      aria-label=${`${label} · 호스트 스토리지 보기`} title=${detail}
      data-testid="topbar-disk-pressure-pill" data-disk-level=${level}
      onClick=${() => navigate(HOST_STORAGE_PATH)}>
      ${icon}<span className="ap-top-label tnum">${label}</span>
    </button>
  `
}

// A stable ref, so the slot is set once when it mounts and cleared when it goes.
const holdKeeperBarSlot = (element: HTMLDivElement | null): void => {
  keeperBarSlot.value = element
}

export function TopBar(): ReactElement {
  const route = currentRoute.value
  const barTabsRef = useRef<HTMLElement>(null)
  const session = authSession.value
  const navDef = WORKSPACE_NAV_BY_ID[route.workspace]
  const mobile = isMobileViewport.value
  const pending = inboxPendingCount.value
  const pendingUnchecked = canAccessMemberWorkspace(session) && inboxUncheckedSources.value.length > 0
  const pendingLabel = pendingUnchecked ? formatInboxPendingCount(pending, true) : `${pending}건 대기`
  const formattedBadge = formatInboxBadge(pending, pendingUnchecked)
  const pendingBadge = formattedBadge ?? '0'
  const unreadInc = unreadIncidentCount.value
  const unreadNotif = unreadNotificationCount.value
  const overlay = activeOverlay.value
  const win = timeWindow.value
  const lang = currentUiLang()
  const navLabel = navDef.labelCopy ? resolveCopy(navDef.labelCopy, lang) : navDef.label

  // The name alone can also identify an Operator Keeper. Retain the
  // selected scope across tabs, without carrying a tab's filters along.
  const keeperAddress = (path: string) => route.query.scope === 'personal'
    ? routeAddress({ path, query: { scope: 'personal' } })
    : path
  // L1 sub-tabs: grouped workspace subtabs OR the 5 Keeper nav groups on `/keepers/:name/*`.
  // Account subtabs only apply when signed in.
  const subtabs = route.workspace === 'keepers' && route.entityId
    ? KEEPER_NAV_GROUPS.map((group) => ({
        id: group.id,
        preloadId: group.defaultTab,
        label: resolveCopy(group.labelCopy, lang),
        path: keeperAddress(keeperPath(route.entityId!, group.defaultTab)),
        active: group.tabs.some((t) => t === route.entityTab),
        access: 'member' as const,
        locked: false,
      }))
    : route.workspace === 'account' && session.kind !== 'signed_in'
      ? []
      : navDef.subtabs
        .map((tab) => {
          const targetPath = resolveSubtabTargetPath(route.workspace, tab, session)
          const preloadId = route.workspace === 'observability' && tab.id === 'sandboxes' && targetPath === ROUTE.infraRepos
            ? 'repos'
            : tab.id
          return {
            id: tab.id,
            preloadId,
            label: tab.labelCopy ? resolveCopy(tab.labelCopy, lang) : tab.label,
            path: targetPath,
            active: isSubtabActive(tab, route.subroute),
            access: tab.access,
            locked: isRouteLockedForSession(tab.access, session),
          }
        })

  const keeperDetail = isKeeperDetail(route)
  const mobilePicker = keeperDetail ? resolveCopy(NAV_ACCESS_COPY.keeperDetailTabs, lang)
    : route.workspace === 'account' ? resolveCopy(NAV_ACCESS_COPY.accountSection, lang)
      : route.workspace === 'observability' ? resolveCopy(NAV_ACCESS_COPY.observabilitySection, lang) : null
  const lockReason = (tab: (typeof subtabs)[number]) =>
    resolveCopy(tab.access === 'admin' ? NAV_ACCESS_COPY.adminOnly : NAV_ACCESS_COPY.memberOnly, lang)

  const renderSubtabLink = (tab: (typeof subtabs)[number]) => {
    const subtabBadge = route.workspace === 'work' && tab.id === 'inbox'
      ? formattedBadge
      : null
    const subtabLabel = tab.locked
      ? `${tab.label} (${lockReason(tab)})`
      : subtabBadge !== null
        ? `${tab.label} (${pendingLabel})`
        : undefined
    return html`
      <a
        key=${tab.id}
        href=${`#${tab.path}`}
        className=${`ap-subtab${tab.active ? ' is-active' : ''}${tab.locked ? ' is-locked' : ''}`}
        aria-current=${tab.active ? 'page' : undefined}
        aria-label=${subtabLabel}
        title=${subtabLabel}
        data-subtab=${tab.id}
        data-rbac-locked=${tab.locked ? 'true' : undefined}
        onPointerEnter=${() => {
          if (!tab.locked && canAccessMemberWorkspace(authSession.peek())) preloadWorkspaceSubroute(route.workspace, tab.preloadId)
        }}
        onFocus=${() => {
          if (!tab.locked && canAccessMemberWorkspace(authSession.peek())) preloadWorkspaceSubroute(route.workspace, tab.preloadId)
        }}
        onClick=${(event: ReactMouseEvent) => {
          if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
          event.preventDefault()
          navigate(tab.path)
        }}
      >
        <span>${tab.label}</span>
        ${subtabBadge !== null && html`
          <span
            className="ap-subtab-badge tnum"
            data-testid="subtab-inbox-badge"
            aria-hidden="true"
            title=${pendingLabel}
          >${subtabBadge}</span>
        `}
        ${tab.locked && html`<${ShellIcon} name="lock" size=${11} />`}
      </a>
    `
  }
  const onSubtabKeyDown = (event: ReactKeyboardEvent) => focusNavigationControl(event, 'a[data-subtab]', 'horizontal')

  // Attached Lane Add-ons grouped by `ui_category` (#56660). Each entry is an
  // instance address, so the menu opens the Add-on directly instead of only
  // landing on the Add-ons tab. The top bar is outside the workspace host's
  // route gate, so it applies the same decision before reading cached entries.
  const showAddonMenu = route.workspace === 'lanes'
    && route.subroute === 'addons'
    && !mobile
    && evaluateRouteAccess(route.access, session).allowed
  const addonMenu = showAddonMenu ? laneAddonMenu.value : []
  const addonShortcuts = useRef<HTMLDetailsElement>(null)
  const installations = addonMenu.flatMap(group => group.entries)
  const closeShortcuts = () => {
    const details = addonShortcuts.current
    if (!details?.open) return
    details.open = false
    details.querySelector('summary')?.focus({ preventScroll: true })
  }

  // A phone on its side has a bar too short for a row of tabs under it and room in
  // its top bar, so the tabs sit there. One Keeper keeps them below: its top bar is hidden.
  const tabsInBar = isPhoneOnItsSide.value && !keeperDetail
  // A row too long for the bar scrolls; the open tab is brought into view.
  useLayoutEffect(() => {
    const nav = barTabsRef.current
    const active = nav?.querySelector('[aria-current="page"]')
    if (!nav || !active) return
    const past = active.getBoundingClientRect().right - nav.getBoundingClientRect().right
    if (past > 0) nav.scrollLeft += past
  }, [tabsInBar, route.path])
  const mobileSubtabs = mobile && subtabs.length > 0 ? html`
    <nav
      ref=${tabsInBar ? barTabsRef : undefined}
      className="ap-mobile-subtabs"
      aria-label=${`${navLabel} ${resolveCopy(NAV_ACCESS_COPY.subtabsSuffix, lang)}`}
      aria-keyshortcuts=${mobilePicker ? undefined : 'ArrowLeft ArrowRight Home End'}
      onKeyDown=${mobilePicker ? undefined : onSubtabKeyDown}
      data-testid="mobile-subtabs"
      data-keeper-detail-nav=${keeperDetail ? '' : undefined}
    >
      ${keeperDetail && html`
        <a className="ap-subtab ap-mobile-back" href=${`#${keeperAddress(ROUTE.keepers)}`} aria-label=${resolveCopy(NAV_ACCESS_COPY.keeperList, lang)}>
          <${ShellIcon} name="back" size=${22} />
        </a>
        <strong className="ap-mobile-title">${route.entityId}</strong>
        ${isPhoneOnItsSide.value && html`<div className="ap-mobile-title-tail" ref=${holdKeeperBarSlot} />`}
      `}
      ${mobilePicker
        ? html`
            <select
              className="ap-select"
              aria-label=${mobilePicker}
              value=${subtabs.find(tab => tab.active)?.path ?? ''}
              onChange=${(event: SyntheticEvent) => navigate((event.currentTarget as HTMLSelectElement).value)}
            >
              ${!subtabs.some(tab => tab.active) && html`<option value="" disabled>${resolveCopy(NAV_ACCESS_COPY.selectTab, lang)}</option>`}
              ${subtabs.map(tab => html`
                <option key=${tab.id} value=${tab.path} disabled=${tab.locked}>
                  ${tab.locked ? `${tab.label} (${lockReason(tab)})` : tab.label}
                </option>
              `)}
            </select>
          `
        : subtabs.map(renderSubtabLink)}
    </nav>
  ` : null

  return html`
    <${Fragment}>
      <header className="ap-topbar" role="banner">
      <div className="ap-topbar-left">
        <${AccountWorkspaceSwitcher} />
      </div>
      ${tabsInBar && mobileSubtabs}

      ${!mobile && subtabs.length > 0 && html`
        <nav className="ap-subtabs" aria-label=${`${navLabel} ${resolveCopy(NAV_ACCESS_COPY.subtabsSuffix, lang)}`}
          aria-keyshortcuts="ArrowLeft ArrowRight Home End"
          onKeyDown=${onSubtabKeyDown}
          data-keeper-detail-nav=${keeperDetail ? '' : undefined}>
          ${subtabs.map(renderSubtabLink)}
        </nav>
      `}

      <div className="ap-topbar-right">
        ${route.supportsTimeWindow && (mobile
          ? html`
              <${PopoverMenu}
                triggerLabel=${html`<span className="tnum">${win}</span>`}
                triggerIcon=${html`<${ShellIcon} name="chevron" size=${11} />`}
                triggerClassName="ap-top-btn ap-win-compact-trigger"
                triggerTestId="time-window-pill"
                popoverTestId="time-window-menu"
                align="right"
                ariaLabel=${`시간 창 선택 (${win})`}
                items=${TIME_WINDOWS.map((w) => ({
                  id: w,
                  label: w,
                  active: win === w,
                  testId: `time-window-option-${w}`,
                  onSelect: () => setTimeWindow(w),
                }))}
              />
            `
          : html`
              <div className="ap-win-group" role="group" aria-label="시간 창 선택" data-testid="time-window-pill">
                ${TIME_WINDOWS.map((w) => html`
                  <button
                    key=${w}
                    type="button"
                    className=${`ap-win-btn tnum${win === w ? ' is-active' : ''}`}
                    aria-pressed=${win === w ? 'true' : 'false'}
                    onClick=${() => setTimeWindow(w)}
                  >
                    ${w}
                  </button>
                `)}
              </div>
            `)}

        <button
          type="button"
          className="ap-top-btn"
          aria-label="명령 팔레트 열기 (⌘K)"
          title="명령 팔레트 열기 (⌘K)"
          data-testid="cmdk-trigger"
          onClick=${openCommandPalette}
        >
          <${ShellIcon} name="search" size=${13} />
          <kbd className="ap-kbd">⌘K</kbd>
        </button>

        <${DiskPressurePill} session=${session} />

        <${ServerBootPill} />
        <${ProvenancePill} />

        ${!mobile && html`
          <button
            type="button"
            className=${`ap-top-btn${pending > 0 || pendingUnchecked ? ' ap-top-btn--warn' : ''}`}
            aria-label=${`Inbox (${pendingLabel})`}
            title=${`Inbox (${pendingLabel})`}
            data-testid="inbox-pill"
            data-zero=${pending === 0 && !pendingUnchecked ? 'true' : undefined}
            onClick=${() => navigate(ROUTE.workInbox)}
          >
            <${ShellIcon} name="inbox" size=${13} />
            <span className="ap-top-label">Inbox</span>
            <span className="ap-top-count tnum" title=${pendingLabel}>${pendingBadge}</span>
          </button>

          <button
            type="button"
            className=${`ap-top-btn${overlay?.kind === 'queue_context' ? ' is-active' : ''}`}
            aria-pressed=${overlay?.kind === 'queue_context' ? 'true' : 'false'}
            aria-label="대기열과 컨텍스트"
            title="대기열과 컨텍스트"
            data-testid="queue-ctx-pill"
            onClick=${toggleQueueContextOverlay}
          >
            <${ShellIcon} name="layers" size=${13} />
          </button>

          <button
            type="button"
            className=${`ap-top-btn${overlay?.kind === 'incidents' ? ' is-active' : ''}${unreadInc > 0 ? ' ap-top-btn--err' : ''}`}
            aria-pressed=${overlay?.kind === 'incidents' ? 'true' : 'false'}
            aria-label=${`Incidents 빠른 보기 [I] (읽지 않음 ${unreadInc}건)`}
            title=${`Incidents 빠른 보기 [I] (읽지 않음 ${unreadInc}건)`}
            data-testid="incidents-pill"
            onClick=${toggleIncidentsOverlay}
          >
            <${ShellIcon} name="bell" size=${13} />
            ${unreadInc > 0 && html`<span className="ap-top-count tnum">${unreadInc}</span>`}
          </button>

          <button
            type="button"
            className=${`ap-top-btn${overlay?.kind === 'notifications' ? ' is-active' : ''}${unreadNotif > 0 ? ' ap-top-btn--warn' : ''}`}
            aria-pressed=${overlay?.kind === 'notifications' ? 'true' : 'false'}
            aria-label=${`알림 빠른 보기 (읽지 않음 ${unreadNotif}건)`}
            title=${`알림 빠른 보기 (읽지 않음 ${unreadNotif}건)`}
            data-testid="notifications-pill"
            onClick=${toggleNotificationsOverlay}
          >
            <${ShellIcon} name="megaphone" size=${13} />
            <span className="ap-top-label">알림</span>
            ${unreadNotif > 0 && html`<span className="ap-top-count tnum" data-testid="notifications-badge">${formatNotificationBadge(unreadNotif)}</span>`}
          </button>

          <button
            type="button"
            className=${`ap-top-btn${shortcutHelpOpen.value ? ' is-active' : ''}`}
            aria-haspopup="dialog"
            aria-expanded=${shortcutHelpOpen.value ? 'true' : 'false'}
            aria-label=${`${resolveCopy(NAV_ACCESS_COPY.shortcutHelp, lang)} (?)`}
            title=${`${resolveCopy(NAV_ACCESS_COPY.shortcutHelp, lang)} (?)`}
            data-testid="shortcut-help-trigger"
            onClick=${toggleShortcutHelp}
          >
            <kbd className="ap-kbd">?</kbd>
          </button>
        `}
      </div>
    </header>
      ${addonMenu.length > 0 && html`
        <details ref=${addonShortcuts} className="ap-addon-menu" data-testid="addon-instance-menu"
          onKeyDown=${(event: ReactKeyboardEvent) => {
            if (event.code === 'KeyJ' || event.code === 'KeyK') event.stopPropagation()
            if (event.key === 'Escape' && addonShortcuts.current?.open) {
              event.stopPropagation()
              closeShortcuts()
            }
          }}>
          <summary>분류별 바로가기 <span>등록된 플러그인 ${installations.length}개</span></summary>
          <nav aria-label="등록된 플러그인">
          ${addonMenu.map((group) => html`
            <div key=${group.category} className="ap-addon-group" data-addon-category=${group.category} role="group" aria-label=${`Add-on 묶음: ${group.label}`}>
              <span className="ap-addon-group-label" aria-hidden="true"><${LaneAddonCategoryTitled} category=${group.category}>${group.label}<//></span>
              ${group.entries.map((entry) => {
                const path = entityPath(ROUTE.lanesAddons, entry.installationId)
                const active = route.entityId === entry.installationId
                const duplicate = installations.some(other => other.installationId !== entry.installationId && other.title === entry.title)
                const label = !entry.enabled ? '사용 중지' : entry.live ? '실행 중' : '실행 미확인'
                return html`
                  <a
                    key=${entry.installationId}
                    href=${`#${path}`}
                    className=${`ap-addon-link${active ? ' is-active' : ''}`}
                    aria-current=${active ? 'page' : undefined}
                    data-subtab=${`addon:${entry.installationId}`}
                    data-addon-instance=${entry.instanceId ?? undefined}
                    title=${`${entry.title} · ${entry.installationId} · ${label}`}
                    onClick=${(event: ReactMouseEvent) => {
                      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
                      event.preventDefault()
                      closeShortcuts()
                      navigate(path)
                    }}
                  >
                    <span>${entry.title}${duplicate && ` · ${entry.installationId}`}</span>
                    <span className=${`ap-addon-presence${entry.live && entry.enabled ? ' is-live' : ''}`}>${label}</span>
                  </a>
                `
              })}
            </div>
          `)}
          </nav>
        </details>
      `}
      ${!tabsInBar && mobileSubtabs}
      ${mobile && keeperDetail && route.entityId && (() => {
        // A wider screen draws this bar in the Keeper's own header (keeper-detail-tabs.ts).
        const entityId = route.entityId
        const activeTab = parseKeeperEntityTab(route.entityTab)
        const activeGroup = keeperNavGroupOf(activeTab)
        if (activeGroup.id !== 'workspace' && activeGroup.id !== 'settings') return null

        const navigateKeeperL2 = (targetTab: 'work-sandbox' | 'files' | 'config' | 'prompt', section?: 'connections') => {
          const query: Record<string, string> = {}
          if (route.query.scope === 'personal') query.scope = 'personal'
          if (section) query.section = section
          navigate(routeAddress({ path: keeperPath(entityId, targetTab), query }))
        }

        if (activeGroup.id === 'workspace') {
          return html`
            <div className="ap-l2-bar ap-keeper-l2-bar" data-testid="keeper-l2-bar" data-keeper-detail-l2="workspace">
              <${SegmentedControl}
                ariaLabel=${resolveCopy(activeGroup.labelCopy, lang)}
                value=${activeTab === 'files' ? 'files' : 'work-sandbox'}
                options=${[
                  { value: 'work-sandbox', label: resolveCopy(KEEPER_SEGMENT_COPY['work-sandbox'], lang), testId: 'keeper-l2-work-sandbox' },
                  { value: 'files', label: resolveCopy(KEEPER_SEGMENT_COPY.files, lang), testId: 'keeper-l2-files' },
                ]}
                onChange=${(next: 'work-sandbox' | 'files') => navigateKeeperL2(next)}
              />
            </div>
          `
        }

        const isConnections = route.query.section === 'connections'
          || route.query.section === 'oauth'
          || route.query.section === 'slack-bot'
        const settingsValue = activeTab === 'prompt' ? 'prompt' : isConnections ? 'connections' : 'config'
        return html`
          <div className="ap-l2-bar ap-keeper-l2-bar" data-testid="keeper-l2-bar" data-keeper-detail-l2="config">
            <${SegmentedControl}
              ariaLabel=${resolveCopy(activeGroup.labelCopy, lang)}
              value=${settingsValue}
              options=${[
                { value: 'config', label: resolveCopy(KEEPER_SEGMENT_COPY.config, lang), testId: 'keeper-l2-config' },
                { value: 'prompt', label: resolveCopy(KEEPER_SEGMENT_COPY.prompt, lang), testId: 'keeper-l2-prompt' },
                { value: 'connections', label: resolveCopy(KEEPER_SEGMENT_COPY.connections, lang), testId: 'keeper-l2-connections' },
              ]}
              onChange=${(next: 'config' | 'prompt' | 'connections') => {
                if (next === 'connections') navigateKeeperL2('config', 'connections')
                else navigateKeeperL2(next)
              }}
            />
          </div>
        `
      })()}
    <//>
  `
}
