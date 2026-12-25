/**
 * Mobile Navigation (the phone layout): 4-Tab Bottom Bar + `More` Sheet.
 *
 * - Primary tabs and the More button retain their 44px touch targets.
 * - More includes the operator timeline alongside the remaining workspaces.
 */

import { html } from '../lib/html'
import {
  type ReactElement,
  useEffect,
  useRef,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import { useFocusScope } from '../lib/use-focus-scope'
import { authSession, canAccessMemberWorkspace } from '../core/auth'
import { NAV_SUBTAB_COPY, currentUiLang, resolveCopy } from '../lib/copy'
import { focusNavigationControl } from '../lib/keyboard'
import {
  WORKSPACE_NAV_BY_ID,
  currentRoute,
  isKeeperTimeline,
  isRouteLockedForSession,
  navigate,
} from '../routes/router'
import { ROUTE } from '../routes/paths'
import type { WorkspaceId } from '../workspaces/types'
import { ConnectorTimelineLink } from './connector-timeline-link'
import { ShellIcon, type ShellIconName } from './icons'
import {
  formatInboxBadge,
  formatInboxPendingCount,
  inboxPendingCount,
  inboxUncheckedSources,
  mobileMoreOpen,
  toggleIncidentsOverlay,
  toggleNotificationsOverlay,
  toggleQueueContextOverlay,
  unreadIncidentCount,
} from './shell-state'
import { formatNotificationBadge } from './notifications/model'
import { unreadNotificationCount } from './notifications/store'

const MOBILE_PRIMARY_TABS: readonly WorkspaceId[] = ['lanes', 'work', 'keepers', 'knowledge']
// The badge on Work counts Inbox, so on a phone that tab opens what it counts.
const MOBILE_TAB_PATH: Readonly<Partial<Record<WorkspaceId, string>>> = { work: ROUTE.workInbox }
const MOBILE_MORE_WORKSPACES: readonly WorkspaceId[] = ['observability', 'models', 'settings', 'account']

export function MobileNav(): ReactElement {
  const route = currentRoute.value
  const session = authSession.value
  const lang = currentUiLang()
  const moreOpen = mobileMoreOpen.value
  const pending = inboxPendingCount.value
  const pendingUnchecked = canAccessMemberWorkspace(session) && inboxUncheckedSources.value.length > 0
  const workBadge = formatInboxBadge(pending, pendingUnchecked)
  const workBadgeLabel = pendingUnchecked
    ? `${resolveCopy(NAV_SUBTAB_COPY.inbox, lang)} ${formatInboxPendingCount(pending, true)}`
    : `${resolveCopy(NAV_SUBTAB_COPY.inbox, lang)} ${pending}건 대기 중`
  const unreadInc = unreadIncidentCount.value
  const unreadNotif = unreadNotificationCount.value
  const sheetRef = useRef<HTMLDivElement>(null)

  useFocusScope({ containerRef: sheetRef, active: moreOpen })

  useEffect(() => {
    if (!moreOpen) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.keyCode === 229) return
      if (event.key === 'Escape') {
        if (typeof document !== 'undefined') {
          const otherModalOpen = Array.from(
            document.querySelectorAll('[role="dialog"][aria-modal="true"]'),
          ).some((el) => el !== sheetRef.current)
          if (otherModalOpen) return
        }
        event.preventDefault()
        event.stopPropagation()
        mobileMoreOpen.value = false
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [moreOpen])

  const timelineActive = canAccessMemberWorkspace(session) && isKeeperTimeline(route)
  const inMore = timelineActive || MOBILE_MORE_WORKSPACES.includes(route.workspace)

  return html`
    ${moreOpen && html`
      <div
        className="ap-sheet-backdrop"
        aria-hidden="true"
        onClick=${() => { mobileMoreOpen.value = false }}
      />
      <div
        ref=${sheetRef}
        className="ap-more-sheet"
        role="dialog"
        aria-modal="true"
        aria-label="더 보기 메뉴"
        data-testid="mobile-more-sheet"
      >
        <div className="ap-more-head">
          <strong>More</strong>
          <button
            type="button"
            className="btn-ghost ap-touch-target"
            aria-label="닫기"
            onClick=${() => { mobileMoreOpen.value = false }}
          >
            <${ShellIcon} name="x" size=${16} />
          </button>
        </div>

        <div className="ap-more-grid">
          ${MOBILE_MORE_WORKSPACES.map((id) => {
            const def = WORKSPACE_NAV_BY_ID[id]
            const locked = isRouteLockedForSession(def.access, session)
            const active = route.workspace === id
            return html`
              <button
                key=${id}
                type="button"
                className=${`ap-more-item ap-touch-target${active ? ' is-active' : ''}${locked ? ' is-locked' : ''}`}
                data-rbac-locked=${locked ? 'true' : undefined}
                onClick=${() => {
                  mobileMoreOpen.value = false
                  navigate(def.defaultPath)
                }}
              >
                <${ShellIcon} name=${id as ShellIconName} size=${16} />
                <span>${resolveCopy(def.labelCopy, lang)}</span>
                ${locked && html`<${ShellIcon} name="lock" size=${12} />`}
              </button>
            `
          })}
          ${canAccessMemberWorkspace(session) && html`<${ConnectorTimelineLink} placement="more" active=${timelineActive} />`}
        </div>

        <div className="ap-more-tools">
          <button
            type="button"
            className="ap-more-item ap-touch-target"
            onClick=${() => {
              mobileMoreOpen.value = false
              toggleNotificationsOverlay()
            }}
          >
            <${ShellIcon} name="bell" size=${16} />
            <span>알림 ${unreadNotif > 0 ? html`(<span className="tnum">${formatNotificationBadge(unreadNotif)}</span>)` : ''}</span>
          </button>
          <button
            type="button"
            className="ap-more-item ap-touch-target"
            onClick=${() => {
              mobileMoreOpen.value = false
              toggleQueueContextOverlay()
            }}
          >
            <${ShellIcon} name="layers" size=${16} />
            <span>대기열 · 컨텍스트</span>
          </button>
          <button
            type="button"
            className="ap-more-item ap-touch-target"
            onClick=${() => {
              mobileMoreOpen.value = false
              toggleIncidentsOverlay()
            }}
          >
            <${ShellIcon} name="alert" size=${16} />
            <span>장애 이력 ${unreadInc > 0 ? html`(<span className="tnum">${unreadInc}</span>)` : ''}</span>
          </button>
        </div>
      </div>
    `}

    <nav
      className="ap-mobile-bar"
      aria-label="모바일 탐색"
      aria-keyshortcuts="ArrowLeft ArrowRight Home End"
      data-testid="mobile-nav-bar"
      onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '.ap-mobile-tab', 'horizontal')}
    >
      ${MOBILE_PRIMARY_TABS.map((id) => {
        const def = WORKSPACE_NAV_BY_ID[id]
        const path = MOBILE_TAB_PATH[id] ?? def.defaultPath
        const active = route.workspace === id && !timelineActive
        const badge = id === 'work' ? workBadge : null
        return html`
          <a
            key=${id}
            href=${`#${path}`}
            className=${`ap-mobile-tab ap-touch-target${active ? ' is-active' : ''}`}
            aria-current=${active ? 'page' : undefined}
            aria-label=${badge !== null ? `${resolveCopy(def.labelCopy, lang)} (${workBadgeLabel})` : undefined}
            data-mobile-nav-id=${id}
            onClick=${(event: ReactMouseEvent) => {
              if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
              event.preventDefault()
              mobileMoreOpen.value = false
              navigate(path)
            }}
          >
            <${ShellIcon} name=${id as ShellIconName} size=${18} />
            <span>${resolveCopy(def.shortLabelCopy, lang)}</span>
            ${badge !== null && html`
              <span className="ap-mobile-count tnum" aria-hidden="true" title=${workBadgeLabel}>${badge}</span>
            `}
          </a>
        `
      })}
      <button
        type="button"
        className=${`ap-mobile-tab ap-touch-target${moreOpen || inMore ? ' is-active' : ''}`}
        aria-expanded=${moreOpen ? 'true' : 'false'}
        aria-label=${unreadInc > 0 ? `더 보기 (읽지 않은 장애 ${unreadInc}건)` : '더 보기'}
        data-testid="mobile-more-trigger"
        onClick=${() => { mobileMoreOpen.value = !moreOpen }}
      >
        <${ShellIcon} name="more" size=${18} />
        <span>더 보기</span>
        ${unreadInc > 0 && html`<span className="ap-mobile-count tnum" aria-hidden="true">${unreadInc}</span>`}
      </button>
    </nav>
  `
}
