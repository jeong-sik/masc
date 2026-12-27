/**
 * Mobile navigation with primary workspaces and a More sheet.
 *
 * - Primary tabs and the More button retain their 44px touch targets.
 * - More includes the operator timeline alongside the remaining workspaces.
 */

import { html } from '../lib/html'
import {
  type ReactElement,
  useEffect,
  useId,
  useRef,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import { useFocusScope } from '../lib/use-focus-scope'
import { authSession, canAccessMemberWorkspace } from '../core/auth'
import { NAV_ACCESS_COPY, currentUiLang, resolveCopy, tCommon } from '../lib/copy'
import { focusNavigationControl } from '../lib/keyboard'
import {
  WORKSPACE_NAV,
  currentRoute,
  inboxTab,
  isKeeperTimeline,
  isRouteLockedForSession,
  navigate,
} from '../routes/router'
import { ConnectorTimelineLink } from './connector-timeline-link'
import { ShellIcon } from './icons'
import {
  inboxNavigationBadge,
  mobileMoreOpen,
  toggleIncidentsOverlay,
  toggleNotificationsOverlay,
  toggleQueueContextOverlay,
  unreadIncidentCount,
} from './shell-state'
import { formatNotificationBadge } from './notifications/model'
import { unreadNotificationCount } from './notifications/store'

const tabs = WORKSPACE_NAV.filter(item => item.mobile === 'tab')
const moreItems = WORKSPACE_NAV.filter(item => item.mobile === 'more')

export function MobileNav(): ReactElement {
  const route = currentRoute.value
  const session = authSession.value
  const lang = currentUiLang()
  const more = resolveCopy(NAV_ACCESS_COPY.more, lang)
  const heading = useId()
  const moreOpen = mobileMoreOpen.value
  const inbox = inboxNavigationBadge.value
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
  const inMore = timelineActive || moreItems.some(item => item.id === route.workspace)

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
        aria-labelledby=${heading}
        data-testid="mobile-more-sheet"
      >
        <div className="ap-more-head">
          <strong id=${heading}>${more}</strong>
          <button
            type="button"
            className="btn-ghost ap-touch-target"
            aria-label=${tCommon('close', lang)}
            onClick=${() => { mobileMoreOpen.value = false }}
          >
            <${ShellIcon} name="x" size=${16} />
          </button>
        </div>

        <div className="ap-more-grid">
          ${moreItems.map(def => {
            const { id } = def
            const locked = isRouteLockedForSession(def.access, session)
            const active = route.workspace === id
            return html`
              <button
                key=${id}
                type="button"
                className=${`ap-more-item ap-touch-target${active ? ' is-active' : ''}${locked ? ' is-locked' : ''}`}
                aria-current=${active ? 'page' : undefined}
                data-rbac-locked=${locked ? 'true' : undefined}
                onClick=${() => {
                  mobileMoreOpen.value = false
                  navigate(def.defaultPath)
                }}
              >
                <${ShellIcon} name=${id} size=${16} />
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
            <span>${resolveCopy(NAV_ACCESS_COPY.notifications, lang)} ${unreadNotif > 0 ? html`(<span className="tnum">${formatNotificationBadge(unreadNotif)}</span>)` : ''}</span>
          </button>
          ${canAccessMemberWorkspace(session) && html`
            <button
              type="button"
              className="ap-more-item ap-touch-target"
              onClick=${() => {
                mobileMoreOpen.value = false
                toggleQueueContextOverlay()
              }}
            >
              <${ShellIcon} name="layers" size=${16} />
              <span>${resolveCopy(NAV_ACCESS_COPY.queueContext, lang)}</span>
            </button>
          `}
          <button
            type="button"
            className="ap-more-item ap-touch-target"
            onClick=${() => {
              mobileMoreOpen.value = false
              toggleIncidentsOverlay()
            }}
          >
            <${ShellIcon} name="alert" size=${16} />
            <span>${resolveCopy(NAV_ACCESS_COPY.incidents, lang)} ${unreadInc > 0 ? html`(<span className="tnum">${unreadInc}</span>)` : ''}</span>
          </button>
        </div>
      </div>
    `}

    <nav
      className="ap-mobile-bar"
      aria-label=${resolveCopy(NAV_ACCESS_COPY.mobile, lang)}
      aria-keyshortcuts="ArrowLeft ArrowRight Home End"
      data-testid="mobile-nav-bar"
      onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '.ap-mobile-tab', 'horizontal')}
    >
      ${tabs.map(def => {
        const { id } = def
        const destination = inboxTab(def)
        const path = destination?.path ?? def.defaultPath
        const active = route.workspace === id && !timelineActive
        const badge = destination ? inbox : null
        return html`
          <a
            key=${id}
            href=${`#${path}`}
            className=${`ap-mobile-tab ap-touch-target${active ? ' is-active' : ''}`}
            aria-current=${active ? 'page' : undefined}
            aria-label=${badge !== null ? `${resolveCopy(def.labelCopy, lang)} (${badge.label})` : undefined}
            data-mobile-nav-id=${id}
            onClick=${(event: ReactMouseEvent) => {
              if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
              event.preventDefault()
              mobileMoreOpen.value = false
              navigate(path)
            }}
          >
            <${ShellIcon} name=${id} size=${18} />
            <span className="ap-mobile-label">${resolveCopy(def.shortLabelCopy, lang)}</span>
            ${badge !== null && html`
              <span className="ap-mobile-count tnum" aria-hidden="true" title=${badge.label}>${badge.text}</span>
            `}
          </a>
        `
      })}
      <button
        type="button"
        className=${`ap-mobile-tab ap-touch-target${moreOpen || inMore ? ' is-active' : ''}`}
        aria-haspopup="dialog"
        aria-expanded=${moreOpen ? 'true' : 'false'}
        aria-label=${unreadInc > 0 ? resolveCopy({
          ko: `${more} (읽지 않은 장애 ${unreadInc}건)`,
          en: `${more} (${unreadInc} unread ${unreadInc === 1 ? 'incident' : 'incidents'})`,
        }, lang) : more}
        data-testid="mobile-more-trigger"
        onClick=${(event: ReactMouseEvent<HTMLButtonElement>) => {
          event.currentTarget.focus({ preventScroll: true })
          mobileMoreOpen.value = !moreOpen
        }}
      >
        <${ShellIcon} name="more" size=${18} />
        <span className="ap-mobile-label">${more}</span>
        ${unreadInc > 0 && html`<span className="ap-mobile-count tnum" aria-hidden="true">${unreadInc}</span>`}
      </button>
    </nav>
  `
}
