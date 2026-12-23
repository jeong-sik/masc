/**
 * Proposal A+ Ultra-Lean Application Shell (`src/app.ts`).
 *
 * - Strict capability-gated boot: `bootstrapAuthSession()` -> `startObserverStream()`
 *   (zero speculative 401/403/404 requests; zero hidden `DashboardHealthStrip`; zero `CopilotDock` FAB).
 * - Declarative RBAC guard via `evaluateRouteAccess()` (blocks non-Admin from mounting `/infra/*` or `/settings`).
 * - Lazy workspace loading via `getWorkspaceComponent()` + lazy `CommandPalette`.
 * - Single Read-Only `QuickPeekDrawer` host (`inspect | queue_context | incidents`).
 */

import { html, lazy } from './lib/html'
import { focusShortcutSearchInput, isDisabledOrHiddenSearchTarget } from './lib/shortcut-search'
import { RelayEnvironmentProvider } from 'react-relay'
import { getRelayEnvironment } from './core/relay-environment'
import { loadFailureShown } from './lib/lazy-component'
import {
  Component,
  type ReactNode,
  type ReactElement,
  Suspense,
  useCallback,
  useDeferredValue,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type FocusEvent as ReactFocusEvent,
} from 'react'
import {
  authSession,
  bootstrapAuthSession,
  canAccessMemberWorkspace,
  installAuthLifecycleGuards,
  isAuthenticated,
  sessionEpoch,
  type AuthSession,
} from './core/auth'
import { startObserverStream, stopObserverStream } from './core/observer'
import { serverBoot } from './core/server-boot'
import { startServerBootWatch } from './core/server-boot-watch'
import { releaseAllViewStreams } from './core/view-stream-slot'
import { isEditableTarget, isImeComposing, isNonEditableKeyCode } from './lib/keyboard'
import {
  KEEPER_NAV_GROUPS,
  KEEPER_TIMELINE,
  TRUNK_NAV,
  WORKSPACE_NAV_BY_ID,
  currentRoute,
  evaluateRouteAccess,
  initAPlusRouter,
  isKeeperDetail,
  isKeeperTimeline,
  isRouteLockedForSession,
  isSubtabActive,
  navigate,
  resolveSubtabTargetPath,
  routeAddress,
  type ResolvedRoute,
  type RouteGuardDecision,
} from './routes/router'
import { screenName } from './routes/screen-name'
import { entryPreloader, getWorkspaceComponent, preloadWorkspace, WorkspaceLoadError } from './workspaces/registry'
import { WorkspaceLoading } from './workspaces/workspace-loading'
import { ShellIcon } from './shell/icons'
import { MobileNav } from './shell/mobile-nav'
import { readLaneAddons } from './workspaces/runtime/addon-address'
import { installShellNotifications, refreshShellNotifications } from './shell/notifications/install'
import { NavRail } from './shell/nav-rail'
import { ServerBootCard } from './shell/server-boot-view'
import { TopBar } from './shell/top-bar'
import {
  closeActiveOverlay,
  commandPaletteMounted,
  commandPaletteOpen,
  currentShellOverlay,
  dismissShellToast,
  hasFastApprovalStripContent,
  installShellObservers,
  installViewportListener,
  isMobileViewport,
  openInspectDrawer,
  pauseShellToastTimer,
  pushShellToast,
  recordIncident,
  refreshPendingHitl,
  resumeShellToastTimer,
  shellToasts,
  shortcutHelpMounted,
  shortcutHelpOpen,
  toggleCommandPalette,
  toggleIncidentsOverlay,
  toggleQueueContextOverlay,
  toggleRail,
  toggleShortcutHelp,
} from './shell/shell-state'

import { DocumentPageViewerHost } from './workspaces/knowledge/document-page-viewer-state'
import { ROUTE, keeperPath } from './routes/paths'

const LazyFastApprovalStrip = lazy(async () => ({
  default: (await import('./shell/fast-approval-strip')).FastApprovalStrip,
}))

const LazyCommandPalette = lazy(async () => ({
  default: (await import('./shell/command-palette')).CommandPalette,
}))

const LazyShortcutHelpModal = lazy(async () => ({
  default: (await import('./shell/shortcut-help-modal')).ShortcutHelpModal,
}))

const LazyQuickPeekDrawer = lazy(async () => ({
  default: (await import('./components/primitives/quick-peek-drawer')).QuickPeekDrawer,
}))

const LazyStructuredPayloadView = lazy(async () => ({
  default: (await import('./components/primitives/structured-payload')).StructuredPayloadView,
}))

const LazyQueueContextOverlayBody = lazy(async () => ({
  default: (await import('./shell/queue-context-overlay')).QueueContextOverlayBody,
}))

const LazyIncidentsOverlayBody = lazy(async () => ({
  default: (await import('./shell/incidents-overlay')).IncidentsOverlayBody,
}))

const LazyNotificationsOverlayBody = lazy(async () => ({
  default: (await import('./shell/notifications-overlay')).NotificationsOverlayBody,
}))

/**
 * Pure predicate guarding the first `⌘K` / `Ctrl+K` Command Palette bootstrap shortcut
 * against IME composition, extra modifiers, and already-handled events.
 */
export function shouldBootstrapCommandPaletteShortcut(
  event: Pick<KeyboardEvent, 'altKey' | 'ctrlKey' | 'key' | 'metaKey'>
    & Partial<Pick<KeyboardEvent, 'shiftKey' | 'defaultPrevented' | 'isComposing' | 'keyCode'>>,
  mounted: boolean,
): boolean {
  if (mounted || event.defaultPrevented || isImeComposing(event)) return false
  if (event.altKey || event.shiftKey) return false
  if (event.key.toLowerCase() !== 'k') return false
  return (event.metaKey && !event.ctrlKey) || (event.ctrlKey && !event.metaKey)
}

/**
 * Cycles unlocked L1 subtabs of the active workspace (or the 5 grouped Keeper L1
 * tabs when viewing `/keepers/:name/*`). Returns `true` when navigation fired.
 */
export function cycleWorkspaceSubtab(direction: -1 | 1): boolean {
  const route = currentRoute.peek()
  const session = authSession.peek()

  if (isKeeperDetail(route) && route.entityId) {
    const idx = KEEPER_NAV_GROUPS.findIndex((group) => group.tabs.some((tab) => tab === route.entityTab))
    if (idx < 0) return false
    const nextIdx = (idx + direction + KEEPER_NAV_GROUPS.length) % KEEPER_NAV_GROUPS.length
    const nextGroup = KEEPER_NAV_GROUPS[nextIdx]!
    const target = route.query.scope === 'personal'
      ? routeAddress({ path: keeperPath(route.entityId, nextGroup.defaultTab), query: { scope: 'personal' } })
      : keeperPath(route.entityId, nextGroup.defaultTab)
    navigate(target)
    return true
  }

  const navDef = WORKSPACE_NAV_BY_ID[route.workspace]
  const unlocked = navDef.subtabs.filter((tab) => !isRouteLockedForSession(tab.access, session))
  if (unlocked.length <= 1) return false
  const idx = unlocked.findIndex((tab) => isSubtabActive(tab, route.subroute))
  const start = idx >= 0 ? idx : 0
  const nextIdx = (start + direction + unlocked.length) % unlocked.length
  const nextTab = unlocked[nextIdx]
  if (!nextTab) return false
  navigate(resolveSubtabTargetPath(route.workspace, nextTab, session))
  return true
}

/** Focuses the first visible enabled search input in `#main-content`. */
export function focusCurrentSearchInput(): boolean {
  if (typeof document === 'undefined') return false
  if (focusShortcutSearchInput(document)) return true
  const candidates = document.querySelectorAll<HTMLInputElement | HTMLTextAreaElement>(
    '#main-content input[type="search"]',
  )
  for (const el of candidates) {
    if (isDisabledOrHiddenSearchTarget(el)) continue
    el.focus()
    if (typeof el.select === 'function') el.select()
    return true
  }
  return false
}

interface BoundaryProps {
  readonly resetKey: string
  /** The address of the screen inside. While the next screen loads, the router is at that screen's address. */
  readonly address: string
  readonly children: ReactNode
}

interface BoundaryState {
  readonly error: Error | null
  /** The reset key of the render that first shows the card: for a failure while rendering, the failing screen's
   *  own key. `null` without a card, and for a new card until that render stamps it. */
  readonly raisedUnder: string | null
}

const NO_CARD: BoundaryState = { error: null, raisedUnder: null }

class WorkspaceErrorBoundary extends Component<BoundaryProps, BoundaryState> {
  override state: BoundaryState = NO_CARD

  static getDerivedStateFromError(error: Error): BoundaryState {
    return { error, raisedUnder: null }
  }

  // A card belongs to the address it was raised under. Under any other address there is no card, and the
  // workspace of that address is drawn. A screen that fails to render where it is entered raises its card under
  // its own address, so the boundary tries it once and records its failure once, whichever error it throws.
  static getDerivedStateFromProps(props: BoundaryProps, state: BoundaryState): BoundaryState | null {
    if (state.error === null) return null
    if (state.raisedUnder === null) return { error: state.error, raisedUnder: props.resetKey }
    return state.raisedUnder === props.resetKey ? null : NO_CARD
  }

  override componentDidCatch(error: Error): void {
    // From here on the failure is on screen: a chunk that failed to load may be asked for again.
    loadFailureShown(error)
    recordIncident({
      severity: 'error',
      source: 'workspace',
      summary: `Workspace render error (${this.props.resetKey})`,
      detail: error.message,
    })
  }

  override render() {
    if (this.state.error) {
      const loadFailed = this.state.error instanceof WorkspaceLoadError
        || /dynamically imported module|Loading chunk/i.test(this.state.error.message)
      return html`
        <section className="ap-gate" role="alert">
          <div className="ap-card">
            <h1 className="ap-card-title">
              ${loadFailed ? '대시보드가 새 버전으로 업데이트되었습니다' : '화면을 표시하는 중 오류가 발생했습니다'}
            </h1>
            <p className="ap-muted mono">
              ${loadFailed
                ? '이전 번들 청크가 교체되어 새로고침이 필요합니다. 아래 버튼을 눌러 최신 화면을 불러오세요.'
                : this.state.error.message}
            </p>
            <div className="ap-placeholder-actions">
              <button type="button" className="btn-primary" onClick=${() => {
                if (loadFailed) window.location.reload()
                else this.setState(NO_CARD)
              }}>
                ${loadFailed ? '새로고침' : '다시 시도'}
              </button>
              <button type="button" className="btn-ghost" onClick=${() => {
                navigate(ROUTE.lanes)
                // When the screen inside is Lanes already, nothing changes above: the card is cleared here.
                // The card of any other screen leaves with it. Cleared now, it would draw the failed screen
                // again until Lanes is ready.
                if (this.props.address === ROUTE.lanes) this.setState(NO_CARD)
              }}>
                Lanes로 이동
              </button>
            </div>
          </div>
        </section>
      `
    }
    return this.props.children
  }
}

function SkipLink(): ReactElement {
  return html`
    <a
      href="#main-content"
      className="sr-only"
      onClick=${(event: ReactMouseEvent) => {
        const main = document.getElementById('main-content')
        if (!main) return
        event.preventDefault()
        main.focus()
      }}
    >
      Skip to main content
    </a>
  `
}

export function ShellToastHost(): ReactElement | null {
  const items = shellToasts.value
  if (items.length === 0) return null
  return html`
    <div className="ap-toast-host" aria-live="polite" aria-atomic="true">
      ${items.map((toast) => html`
        <div
          key=${toast.id}
          role=${toast.tone === 'error' ? 'alert' : 'status'}
          className=${`ap-toast ap-toast--${toast.tone}`}
          data-toast-id=${toast.id}
          onMouseEnter=${() => pauseShellToastTimer(toast.id, 'hover')}
          onMouseLeave=${() => resumeShellToastTimer(toast.id, 'hover')}
          onFocus=${() => pauseShellToastTimer(toast.id, 'focus')}
          onBlur=${(event: ReactFocusEvent) => {
            const host = event.currentTarget as HTMLElement | null
            const nextTarget = event.relatedTarget as Node | null
            if (host && nextTarget && host.contains(nextTarget)) return
            resumeShellToastTimer(toast.id, 'focus')
          }}
        >
          <span>${toast.message}</span>
          <button
            type="button"
            className="ap-toast-close"
            aria-label="닫기"
            onClick=${() => dismissShellToast(toast.id)}
          >
            <${ShellIcon} name="x" size=${13} />
          </button>
        </div>
      `)}
    </div>
  `
}

/** How long the gate waits after one try to reach the server before the next. */
export const RECONNECT_EVERY_MS = 5_000

/**
 * The gate while the server cannot be reached. It tries again on its own, so
 * a server that is still starting needs no press. A press tries at once, or
 * joins the try already out, and the button says so until that try ends: one
 * try can take the whole bootstrap deadline. The tries the gate makes on its
 * own change nothing on screen, so the gate does not flicker every few
 * seconds and a screen reader is not read the alert again each time.
 */
function ServerUnreachableGate({ reason }: { readonly reason: string }): ReactElement {
  const [pressed, setPressed] = useState(false)
  const attempt = useRef<Promise<void> | null>(null)
  const shown = useRef(true)
  const boot = serverBoot.value
  const lastBoot = useRef(boot)

  const reconnect = useCallback((): Promise<void> => {
    if (attempt.current) return attempt.current
    const run = bootstrapAuthSession()
      .then(() => startObserverStream())
      .finally(() => { attempt.current = null })
    attempt.current = run
    return run
  }, [])
  const press = (): void => {
    setPressed(true)
    void reconnect().finally(() => { if (shown.current) setPressed(false) })
  }

  useEffect(() => {
    shown.current = true
    let timer: number | undefined
    const wait = (): void => {
      timer = window.setTimeout(() => {
        void reconnect().then(() => { if (shown.current) wait() })
      }, RECONNECT_EVERY_MS)
    }
    wait()
    return () => {
      shown.current = false
      window.clearTimeout(timer)
    }
  }, [reconnect])

  // The server says it started: try at once, not at the next 5 s tick.
  useEffect(() => {
    const changed = lastBoot.current !== boot
    lastBoot.current = boot
    if (changed && boot?.kind === 'serving') void reconnect()
  }, [boot, reconnect])

  if (boot?.kind === 'booting' || boot?.kind === 'settling') {
    return html`<${ServerBootCard} boot=${boot} />`
  }

  return html`
    <section className="ap-gate" role="alert" data-testid="route-gate-unavailable">
      <div className="ap-card">
        <h1 className="ap-card-title">
          ${boot?.kind === 'not_ready' ? 'MASC 서버가 아직 준비되지 않았습니다' : 'MASC 서버에 연결할 수 없습니다'}
        </h1>
        <p className="ap-muted">${reason}</p>
        <p className="ap-muted" data-testid="route-gate-unavailable-retry">
          연결될 때까지 ${RECONNECT_EVERY_MS / 1000}초마다 다시 시도합니다.
        </p>
        <div className="ap-placeholder-actions">
          <button
            type="button"
            className="btn-primary"
            disabled=${pressed}
            aria-busy=${pressed ? 'true' : undefined}
            onClick=${press}
          >
            ${pressed ? '연결 중…' : '다시 연결'}
          </button>
          <button type="button" className="btn-ghost" onClick=${() => navigate(ROUTE.account)}>
            Account / Targets
          </button>
        </div>
      </div>
    </section>
  `
}

/**
 * Addresses with the same workspace and subroute are drawn by one screen. It draws the rest of the address
 * (an entity, an entity tab, the query) itself, at once: a field that follows the query is never drawn with
 * the query it is leaving, which would put the old value back under the typing.
 */
function drawnBySameScreen(a: ResolvedRoute, b: ResolvedRoute): boolean {
  return a.workspace === b.workspace && a.subroute === b.subroute
}

/** One function for every render, so a screen kept on display is not handed a new one when the address moves. */
function navigateFromScreen(path: string): void {
  navigate(path)
}

function WorkspaceHost(): ReactElement {
  const mainRef = useRef<HTMLElement>(null)
  const route = currentRoute.value
  const session = authSession.value
  const epoch = sessionEpoch.value
  // The router's address is a store, so React cannot draw a move to it as a Transition (react.dev,
  // useSyncExternalStore, Caveats). A screen whose code has not arrived would show the loading fallback,
  // and React reveals what replaces a fallback at most once every 300ms (react.dev, Suspense, Caveats):
  // the next screen, and every read its effects start, would wait for that. The deferred address is React
  // state. Drawing the next screen from it, React keeps the screen on display until the next one is ready.
  const deferredRoute = useDeferredValue(route)
  const deferredEpoch = useDeferredValue(epoch)
  const decision = evaluateRouteAccess(route.access, session)
  const deferredAllowed = useDeferredValue(decision.allowed)
  // The screen that is left is kept only if the last deferred commit drew it, and only if this session may
  // still open it. A screen from another session epoch, or one a gate was drawn in place of, was not drawn:
  // keeping it would mount it, under a new key or for the first time, and send its reads only for the next
  // one to replace it. A move inside one screen and a gate are drawn at once, so a move to another screen
  // before their deferred commit keeps the screen the deferred value still holds, for one re-render.
  const shown = decision.allowed && deferredAllowed && deferredEpoch === epoch
    && !drawnBySameScreen(deferredRoute, route)
    && evaluateRouteAccess(deferredRoute.access, session).allowed
    ? deferredRoute
    : route
  const mayPreload = decision.allowed || (decision.reason === 'probing' && route.access === 'member')
  // The code and the reads of the next screen start at the move, not when the screen is drawn.
  const preload = entryPreloader(route)
  useLayoutEffect(() => {
    if (mayPreload) void preload?.(route.subroute, 'navigation').catch(() => {})
  }, [mayPreload, route.workspace, route.subroute, preload])
  // The next screen is drawn from the top. React may run the passive effects of a commit made from the
  // deferred address after the browser paints it; a layout effect moves the scroll inside the commit.
  useLayoutEffect(() => {
    if (mainRef.current) mainRef.current.scrollTop = 0
  }, [shown.workspace, shown.subroute])
  // The navigation marks the next screen at once. While the screen that is left stays on display, the main
  // area says it is busy and dims after a moment (react.dev, useDeferredValue, "Indicating that the content
  // is stale"); a body that stayed as it was would read as a click that did nothing.
  const isStale = shown !== route
  return html`
    <main
      ref=${mainRef}
      id="main-content"
      tabIndex=${-1}
      className=${isStale ? 'ap-main ap-main--stale' : 'ap-main'}
      aria-busy=${isStale ? 'true' : undefined}
    >
      ${drawWorkspace(route, shown, decision, session, epoch)}
    </main>
  `
}

/** A gate when this session may not open the address, else the screen drawn for `shown` under the epoch's key. */
function drawWorkspace(
  route: ResolvedRoute,
  shown: ResolvedRoute,
  decision: RouteGuardDecision,
  session: AuthSession,
  epoch: number,
): ReactElement {
  if (!decision.allowed) {
    if (decision.reason === 'probing') {
      if (route.access === 'member') {
        preloadWorkspace(route.workspace)
      }
      return html`
        <section className="ap-gate" role="status" data-testid="route-gate-probing">
          <div className="ap-card">
            <p className="ap-muted">세션 및 권한을 확인하는 중…</p>
          </div>
        </section>
      `
    }
    if (decision.reason === 'role_restricted') {
      return html`
        <section className="ap-gate" role="status" data-testid="route-gate-role-restricted">
          <div className="ap-card">
            <span className="ap-eyebrow">RBAC · ROLE RESTRICTED</span>
            <h1 className="ap-card-title">대시보드 접근 권한이 없습니다</h1>
            <p className="ap-muted">
              현재 역할은 <code className="mono">${route.path}</code> 조회 권한이 없습니다.
              권한 없는 API 요청은 전송하지 않습니다.
            </p>
            <div className="ap-placeholder-actions">
              <button type="button" className="btn-primary" onClick=${() => navigate(ROUTE.account)}>
                Account 확인
              </button>
            </div>
          </div>
        </section>
      `
    }
    if (decision.reason === 'admin_only') {
      const destination = isKeeperTimeline(route) ? KEEPER_TIMELINE.label : route.path
      return html`
        <section className="ap-gate" role="status" data-testid="route-gate-admin-only">
          <div className="ap-card">
            <span className="ap-eyebrow">RBAC · ADMIN ONLY</span>
            <h1 className="ap-card-title">관리자 전용 경로입니다</h1>
            <p className="ap-muted">
              현재 계정은 <code className="mono">${destination}</code> 접근 권한이 없습니다.
              권한 없는 API 요청은 전송하지 않습니다.
            </p>
            <div className="ap-placeholder-actions">
              <button type="button" className="btn-primary" onClick=${() => navigate(ROUTE.lanes)}>
                1 Lanes로 이동
              </button>
              <button type="button" className="btn-ghost" onClick=${() => navigate(ROUTE.account)}>
                Account 확인
              </button>
            </div>
          </div>
        </section>
      `
    }
    if (decision.reason === 'account_changed') {
      return html`
        <section className="ap-gate" role="alert" data-testid="route-gate-account-changed">
          <div className="ap-card ap-inline-panel--err">
            <h1 className="ap-card-title">다른 탭에서 계정이 변경되었습니다</h1>
            <p className="ap-muted">세션을 다시 불러온 뒤 계속 진행하세요.</p>
            <div className="ap-placeholder-actions">
              <button
                type="button"
                className="btn-primary"
                onClick=${() => { void bootstrapAuthSession().then(() => startObserverStream()) }}
              >
                세션 다시 불러오기
              </button>
            </div>
          </div>
        </section>
      `
    }
    if (decision.reason === 'unavailable') {
      return html`<${ServerUnreachableGate} reason=${session.kind === 'unavailable' ? session.reason : '서버 응답 없음'} />`
    }
    return html`
      <section className="ap-gate" role="status" data-testid="route-gate-auth-required">
        <div className="ap-card">
          <span className="ap-eyebrow">AUTHENTICATION REQUIRED</span>
          <h1 className="ap-card-title">로그인이 필요합니다</h1>
          <p className="ap-muted">
            인증되지 않은 상태에서는 보호된 데이터를 요청하지 않습니다. Account 화면에서 로그인하세요.
          </p>
          <div className="ap-placeholder-actions">
            <button type="button" className="btn-primary" onClick=${() => navigate(ROUTE.account)}>
              Account 로그인으로 이동
            </button>
          </div>
        </div>
      </section>
    `
  }

  const address = routeAddress(shown)
  const ActiveWorkspace = getWorkspaceComponent(shown.workspace)
  return html`
    <${WorkspaceErrorBoundary} resetKey=${`${epoch}:${address}`} address=${address}>
      <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
        <${ActiveWorkspace}
          key=${epoch}
          route=${shown}
          subroute=${shown.subroute}
          entityId=${shown.entityId}
          entityTab=${shown.entityTab}
          onNavigate=${navigateFromScreen}
          onInspect=${openInspectDrawer}
        />
      <//>
    <//>
  `
}

function FastApprovalHost(): ReactElement | null {
  if (!hasFastApprovalStripContent.value) return null
  // On a phone Inbox lists what the strip would point to, right below it.
  const route = currentRoute.value
  if (isMobileViewport.value && route.workspace === 'work' && route.subroute === 'inbox') return null
  return html`
    <${Suspense} fallback=${null}>
      <${LazyFastApprovalStrip} />
    <//>
  `
}

function QuickPeekHost(): ReactElement | null {
  const overlay = currentShellOverlay.value
  if (overlay === null) return null

  if (overlay.kind === 'queue_context') {
    return html`
      <${Suspense} fallback=${null}>
        <${LazyQuickPeekDrawer}
          open=${true}
          title="Queue & Context"
          onClose=${closeActiveOverlay}
        >
          <${LazyQueueContextOverlayBody} />
        <//>
      <//>
    `
  }

  if (overlay.kind === 'incidents') {
    return html`
      <${Suspense} fallback=${null}>
        <${LazyQuickPeekDrawer}
          open=${true}
          title="Historical Incidents (Ch3)"
          subtitle="[I] Read-Only · Isolated from Live SSOT"
          onClose=${closeActiveOverlay}
        >
          <${LazyIncidentsOverlayBody} />
        <//>
      <//>
    `
  }

  if (overlay.kind === 'notifications') {
    return html`
      <${Suspense} fallback=${null}>
        <${LazyQuickPeekDrawer}
          open=${true}
          title="알림"
          subtitle="Board · Task 판정 · Ask 답변 · Schedule"
          onClose=${closeActiveOverlay}
        >
          <${LazyNotificationsOverlayBody} />
        <//>
      <//>
    `
  }

  const { payload } = overlay
  return html`
    <${Suspense} fallback=${null}>
      <${LazyQuickPeekDrawer}
        open=${true}
        title=${payload.title}
        subtitle=${payload.subtitle}
        onClose=${closeActiveOverlay}
      >
        ${payload.render
          ? payload.render()
          : html`<${LazyStructuredPayloadView}
              value=${payload.data ?? {}}
              defaultCollapsed=${false}
              testId="quick-peek-inspect-payload"
            />`}
      <//>
    <//>
  `
}

function readWindowFocused(): boolean {
  if (typeof document === 'undefined') return true
  if (document.visibilityState === 'hidden') return false
  return typeof document.hasFocus === 'function' ? document.hasFocus() : true
}

export function App(): ReactElement {
  const mobile = isMobileViewport.value
  const route = currentRoute.value
  // A phone dives into one Keeper the way a message thread opens: the
  // Keeper's own bar (with its way back) replaces the top bar and the tabs.
  const dive = mobile && isKeeperDetail(route)
  const name = screenName(route)
  const paletteMounted = commandPaletteMounted.value
  const helpMounted = shortcutHelpMounted.value
  const [windowFocused, setWindowFocused] = useState<boolean>(readWindowFocused)

  useEffect(() => {
    if (typeof window === 'undefined' || typeof document === 'undefined') return
    const onFocus = () => setWindowFocused(document.visibilityState !== 'hidden')
    const onBlur = () => setWindowFocused(false)
    const onVisibility = () => setWindowFocused(readWindowFocused())
    window.addEventListener('focus', onFocus)
    window.addEventListener('blur', onBlur)
    document.addEventListener('visibilitychange', onVisibility)
    return () => {
      window.removeEventListener('focus', onFocus)
      window.removeEventListener('blur', onBlur)
      document.removeEventListener('visibilitychange', onVisibility)
    }
  }, [])

  useEffect(() => { document.title = `${name} · MASC` }, [name])

  // Capability-gated bootstrap: `/health` -> `AuthSession` -> `startObserverStream()`
  useEffect(() => {
    let disposed = false
    let bootstrapped = false
    let lastObserverEpoch = sessionEpoch.peek()
    const stopViewport = installViewportListener()
    const stopRouter = initAPlusRouter()
    const stopAuthGuards = installAuthLifecycleGuards()
    const stopShellObservers = installShellObservers()
    const stopShellNotifications = installShellNotifications()
    const stopServerBootWatch = startServerBootWatch()
    const unsubEpochObserver = sessionEpoch.subscribe((epoch) => {
      if (disposed || !bootstrapped || epoch === lastObserverEpoch) return
      lastObserverEpoch = epoch
      const cur = authSession.peek()
      if (canAccessMemberWorkspace(cur)) {
        void startObserverStream()
      }
    })

    void bootstrapAuthSession().then((session) => {
      if (disposed) return
      bootstrapped = true
      lastObserverEpoch = sessionEpoch.peek()
      if (canAccessMemberWorkspace(session)) {
        void startObserverStream()
        void refreshPendingHitl()
        void refreshShellNotifications('mount')
        void readLaneAddons('mount')
      }
    })

    return () => {
      disposed = true
      unsubEpochObserver()
      stopViewport()
      stopRouter()
      stopAuthGuards()
      stopShellObservers()
      stopShellNotifications()
      stopServerBootWatch()
      stopObserverStream()
      releaseAllViewStreams()
    }
  }, [])

  // Global A+ Shell Keyboard Shortcuts
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isImeComposing(event)) return

      const mod = (event.metaKey && !event.ctrlKey) || (event.ctrlKey && !event.metaKey)
      const lower = event.key.toLowerCase()

      if (shouldBootstrapCommandPaletteShortcut(event, false)) {
        event.preventDefault()
        // A native modal makes the rest of the document, including the palette, inert.
        if (document.querySelector('dialog[open][aria-modal="true"]')) return
        if (
          !commandPaletteOpen.peek() &&
          (shortcutHelpOpen.peek() || document.querySelector('[role="dialog"][aria-modal="true"]'))
        ) {
          return
        }
        toggleCommandPalette()
        return
      }

      if (mod && !event.altKey && !event.shiftKey && lower === 't') {
        if (commandPaletteOpen.peek()) return
        if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) return
        event.preventDefault()
        toggleQueueContextOverlay()
        return
      }

      if (mod || event.altKey || event.ctrlKey || event.metaKey) return
      if (isEditableTarget(event.target)) return
      if (commandPaletteOpen.peek()) return

      const isHelpKey = event.key === '?' || (event.code === 'Slash' && event.shiftKey)
      if (isHelpKey) {
        if (shortcutHelpOpen.peek()) {
          event.preventDefault()
          toggleShortcutHelp()
          return
        }
        if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) return
        event.preventDefault()
        toggleShortcutHelp()
        return
      }

      if (typeof document !== 'undefined' && document.querySelector('[role="dialog"][aria-modal="true"]')) return

      if (!event.shiftKey && (event.key === '[' || isNonEditableKeyCode(event, 'BracketLeft'))) {
        if (cycleWorkspaceSubtab(-1)) event.preventDefault()
        return
      }
      if (!event.shiftKey && (event.key === ']' || isNonEditableKeyCode(event, 'BracketRight'))) {
        if (cycleWorkspaceSubtab(1)) event.preventDefault()
        return
      }
      if (!event.shiftKey && (event.key === '/' || isNonEditableKeyCode(event, 'Slash'))) {
        if (focusCurrentSearchInput()) event.preventDefault()
        return
      }

      if (!event.shiftKey && lower === 'b' && !isMobileViewport.peek()) {
        event.preventDefault()
        toggleRail()
        return
      }
      if (!event.shiftKey && lower === 'i') {
        event.preventDefault()
        toggleIncidentsOverlay()
        return
      }
      if (event.key === ',') {
        event.preventDefault()
        if (isRouteLockedForSession('admin', authSession.peek())) {
          pushShellToast('설정은 관리자 전용입니다.', 'info')
          return
        }
        navigate(ROUTE.settings)
        return
      }
      if (event.key >= '1' && event.key <= String(TRUNK_NAV.length)) {
        const trunk = TRUNK_NAV[Number(event.key) - 1]
        if (trunk) {
          event.preventDefault()
          if (isRouteLockedForSession(trunk.access, authSession.peek())) {
            pushShellToast(
              trunk.access === 'member'
                ? `${trunk.label} 워크스페이스에 접근할 권한이 없습니다.`
                : `${trunk.label} 워크스페이스는 관리자 전용입니다.`,
              'info',
            )
            return
          }
          navigate(trunk.defaultPath)
        }
      }
    }

    document.addEventListener('keydown', onKeyDown)
    return () => document.removeEventListener('keydown', onKeyDown)
  }, [])

  void sessionEpoch.value
  const relayEnvironment = getRelayEnvironment()

  return html`
    <${RelayEnvironmentProvider} environment=${relayEnvironment}>
      <div
        className="ap-shell"
        data-workspace=${route.workspace}
        data-mobile=${mobile ? 'true' : 'false'}
        data-dive=${dive ? 'true' : undefined}
        data-authenticated=${isAuthenticated.value ? 'true' : 'false'}
        data-window-focused=${windowFocused ? 'true' : 'false'}
      >
        <${SkipLink} />
        <${TopBar} />
        <${FastApprovalHost} />

        <div className="ap-stage">
          ${!mobile && html`<${NavRail} />`}
          <${WorkspaceHost} />
          <${QuickPeekHost} />
        </div>

        ${mobile && !dive && html`<${MobileNav} />`}
        <${ShellToastHost} />
        <${DocumentPageViewerHost} />

        ${paletteMounted && html`
          <${Suspense} fallback=${null}>
            <${LazyCommandPalette} />
          <//>
        `}
        ${helpMounted && html`
          <${Suspense} fallback=${null}>
            <${LazyShortcutHelpModal} workspace=${route.workspace} subroute=${route.subroute} />
          <//>
        `}
      </div>
    <//>
  `
}
