/**
 * Collapsible navigation rail.
 *
 * - `[b]` toggle (`208px` expanded ↔ `56px` collapsed).
 * - Auto-collapses at `<=1440px` whenever Quick-Peek Drawer / Overlay opens.
 * - Workspace shortcuts follow TRUNK_NAV. The timeline is a child of Keepers.
 * - Declarative RBAC gating: displays explicit lock signifiers (`data-rbac-locked="true"`)
 *   distinguishing Admin-only routes (`/infra/*`, `/settings`) from member routes
 *   (locked for `player`) without firing speculative 403 fetches.
 */

import { html } from '../lib/html'
import type {
  ReactElement,
  MouseEvent as ReactMouseEvent,
  KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { authSession, canAccessMemberWorkspace } from '../core/auth'
import { NAV_ACCESS_COPY, currentUiLang, resolveCopy, type UiLang } from '../lib/copy'
import { focusNavigationControl } from '../lib/keyboard'
import {
  FOOTER_NAV,
  TRUNK_NAV,
  currentRoute,
  isKeeperTimeline,
  isRouteLockedForSession,
  navigate,
  type WorkspaceNavDef,
} from '../routes/router'
import { preloadWorkspace } from '../workspaces/registry'
import { ConnectorTimelineLink } from './connector-timeline-link'
import { ShellIcon, type ShellIconName } from './icons'
import {
  formatInboxBadge,
  formatInboxPendingCount,
  inboxPendingCount,
  inboxUncheckedSources,
  railExpanded,
  toggleRail,
} from './shell-state'
import { ROUTE } from '../routes/paths'

function iconForWorkspace(id: WorkspaceNavDef['id']): ShellIconName {
  return id
}

function renderNavItem(
  item: WorkspaceNavDef,
  isActive: boolean,
  expanded: boolean,
  badgeText: string | null,
  badgeLabel: string | null,
  locked: boolean,
  lang: UiLang,
): ReactElement {
  const badge = item.id === 'work' ? badgeText : null
  const label = item.labelCopy ? resolveCopy(item.labelCopy, lang) : item.label
  const lockReason = resolveCopy(item.access === 'admin' ? NAV_ACCESS_COPY.adminOnly : NAV_ACCESS_COPY.memberOnly, lang)
  const baseTooltip = locked
    ? `${label} (${lockReason})`
    : item.shortcut
      ? `${label} [${item.shortcut}]`
      : label
  const tooltip = !locked && badge !== null && badgeLabel
    ? `${baseTooltip} · ${badgeLabel}`
    : baseTooltip

  return html`
    <a
      key=${item.id}
      href=${`#${item.defaultPath}`}
      className=${`ap-rail-item${isActive ? ' is-active' : ''}${locked ? ' is-locked' : ''}`}
      aria-current=${isActive ? 'page' : undefined}
      aria-label=${tooltip}
      title=${tooltip}
      data-nav-id=${item.id}
      data-rbac-locked=${locked ? 'true' : undefined}
      onPointerEnter=${() => {
        if (!locked && canAccessMemberWorkspace(authSession.peek())) preloadWorkspace(item.id)
      }}
      onFocus=${() => {
        if (!locked && canAccessMemberWorkspace(authSession.peek())) preloadWorkspace(item.id)
      }}
      onClick=${(event: ReactMouseEvent) => {
        if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
        event.preventDefault()
        navigate(item.defaultPath)
      }}
    >
      <span className="ap-rail-icon">
        <${ShellIcon} name=${iconForWorkspace(item.id)} size=${16} />
      </span>
      ${expanded && html`
        <span className="ap-rail-label">${label}</span>
      `}
      ${locked && html`
        <span className="ap-rail-lock" aria-label=${lockReason} title=${lockReason}>
          <${ShellIcon} name="lock" size=${12} />
        </span>
      `}
      ${!locked && badge !== null && html`
        <span
          className=${expanded ? 'ap-rail-badge tnum' : 'ap-rail-count tnum'}
          aria-label=${badgeLabel ?? undefined}
          title=${badgeLabel ?? undefined}
        >${badge}</span>
      `}
      ${expanded && !locked && badge === null && item.shortcut && html`
        <kbd className="ap-rail-kbd" aria-hidden="true">${item.shortcut}</kbd>
      `}
    </a>
  `
}

export function NavRail(): ReactElement {
  const expanded = railExpanded.value
  const route = currentRoute.value
  const session = authSession.value
  const lang = currentUiLang()
  const timelineActive = canAccessMemberWorkspace(session) && isKeeperTimeline(route)
  const pending = inboxPendingCount.value
  const pendingUnchecked = canAccessMemberWorkspace(session) && inboxUncheckedSources.value.length > 0
  const workBadge = formatInboxBadge(pending, pendingUnchecked)
  const workBadgeLabel = pendingUnchecked
    ? `Inbox ${formatInboxPendingCount(pending, true)}`
    : `Inbox ${pending}건 대기 중`

  return html`
    <nav
      className="ap-rail"
      aria-label="주 탐색"
      data-expanded=${expanded ? 'true' : 'false'}
    >
      <div className="ap-rail-brand">
        <a
          href="#/lanes"
          className="ap-brand-link"
          aria-label="MASC 홈 (Lanes)"
          onClick=${(event: ReactMouseEvent) => {
            if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
            event.preventDefault()
            navigate(ROUTE.lanes)
          }}
        >
          <span className="ap-brand-mark" aria-hidden="true">M</span>
          ${expanded && html`<span className="ap-brand-name">MASC</span>`}
        </a>
        <button
          type="button"
          className="ap-rail-toggle"
          aria-label=${expanded ? '사이드바 접기 [b]' : '사이드바 펼치기 [b]'}
          aria-expanded=${expanded ? 'true' : 'false'}
          title=${expanded ? '사이드바 접기 [b]' : '사이드바 펼치기 [b]'}
          onClick=${toggleRail}
        >
          <${ShellIcon} name="sidebar" size=${15} />
        </button>
      </div>

      <div
        className="ap-rail-trunks"
        role="group"
        aria-label="워크스페이스"
        aria-keyshortcuts="ArrowUp ArrowDown Home End"
        onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, 'a[data-nav-id]', 'vertical')}
      >
        ${TRUNK_NAV.flatMap((item) => {
          const link = renderNavItem(
            item,
            route.workspace === item.id && !timelineActive,
            expanded,
            workBadge,
            workBadgeLabel,
            isRouteLockedForSession(item.access, session),
            lang,
          )
          if (item.id !== 'keepers' || !canAccessMemberWorkspace(session)) return [link]
          return [link, html`
            <${ConnectorTimelineLink} key="keeper-connectors" placement=${expanded ? 'rail' : 'compact'} active=${timelineActive} />
          `]
        })}
      </div>

      <div className="ap-rail-footer" role="group" aria-label="시스템">
        ${FOOTER_NAV.map((item) => {
          const isActive = route.workspace === item.id
          // When active inside a subroute with its own access level (e.g. `#/settings/connectors`),
          // evaluate the active route's access against the session so members are unlocked while
          // non-members (`player` / signed-out) retain the RBAC lock signifier.
          const isLocked = isActive
            ? isRouteLockedForSession(route.access, session)
            : isRouteLockedForSession(item.access, session)
          return renderNavItem(item, isActive, expanded, null, null, isLocked, lang)
        })}
      </div>
    </nav>
  `
}
