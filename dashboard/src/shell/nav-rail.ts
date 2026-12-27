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
  DASHBOARD_HOME,
  FOOTER_NAV,
  TRUNK_NAV,
  WORKSPACE_NAV_BY_ID,
  currentRoute,
  inboxTab,
  isKeeperTimeline,
  isRouteLockedForSession,
  navigate,
  type WorkspaceNavDef,
} from '../routes/router'
import { preloadWorkspace } from '../workspaces/registry'
import { ConnectorTimelineLink } from './connector-timeline-link'
import { ShellIcon, type ShellIconName } from './icons'
import {
  inboxNavigationBadge,
  type InboxNavigationBadge,
  railExpanded,
  toggleRail,
} from './shell-state'

function iconForWorkspace(id: WorkspaceNavDef['id']): ShellIconName {
  return id
}

function renderNavItem(
  item: WorkspaceNavDef,
  isActive: boolean,
  expanded: boolean,
  badge: InboxNavigationBadge | null,
  locked: boolean,
  lang: UiLang,
): ReactElement {
  const label = resolveCopy(item.labelCopy, lang)
  const lockReason = resolveCopy(item.access === 'admin' ? NAV_ACCESS_COPY.adminOnly : NAV_ACCESS_COPY.memberOnly, lang)
  const baseTooltip = locked
    ? `${label} (${lockReason})`
    : item.shortcut
      ? `${label} [${item.shortcut}]`
      : label
  const tooltip = !locked && badge !== null
    ? `${baseTooltip} · ${badge.label}`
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
          aria-label=${badge.label}
          title=${badge.label}
        >${badge.text}</span>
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
  const inbox = inboxNavigationBadge.value
  const home = resolveCopy(WORKSPACE_NAV_BY_ID[DASHBOARD_HOME.workspace].labelCopy, lang)
  const toggle = resolveCopy(expanded
    ? { ko: '사이드바 접기 [b]', en: 'Collapse sidebar [b]' }
    : { ko: '사이드바 펼치기 [b]', en: 'Expand sidebar [b]' }, lang)

  return html`
    <nav
      className="ap-rail"
      aria-label=${resolveCopy({ ko: '주 탐색', en: 'Main navigation' }, lang)}
      data-expanded=${expanded ? 'true' : 'false'}
    >
      <div className="ap-rail-brand">
        <a
          href=${'#' + DASHBOARD_HOME.path}
          className="ap-brand-link"
          aria-label=${resolveCopy({ ko: `MASC 홈 (${home})`, en: `MASC home (${home})` }, lang)}
          onClick=${(event: ReactMouseEvent) => {
            if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
            event.preventDefault()
            navigate(DASHBOARD_HOME.path)
          }}
        >
          <span className="ap-brand-mark" aria-hidden="true">M</span>
          ${expanded && html`<span className="ap-brand-name">MASC</span>`}
        </a>
        <button
          type="button"
          className="ap-rail-toggle"
          aria-label=${toggle}
          aria-expanded=${expanded ? 'true' : 'false'}
          title=${toggle}
          onClick=${toggleRail}
        >
          <${ShellIcon} name="sidebar" size=${15} />
        </button>
      </div>

      <div
        className="ap-rail-trunks"
        role="group"
        aria-label=${resolveCopy({ ko: '작업 공간', en: 'Workspaces' }, lang)}
        aria-keyshortcuts="ArrowUp ArrowDown Home End"
        onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, 'a[data-nav-id]', 'vertical')}
      >
        ${TRUNK_NAV.flatMap((item) => {
          const link = renderNavItem(
            item,
            route.workspace === item.id && !timelineActive,
            expanded,
            inboxTab(item) ? inbox : null,
            isRouteLockedForSession(item.access, session),
            lang,
          )
          if (item.id !== 'keepers' || !canAccessMemberWorkspace(session)) return [link]
          return [link, html`
            <${ConnectorTimelineLink} key="keeper-connectors" placement=${expanded ? 'rail' : 'compact'} active=${timelineActive} />
          `]
        })}
        ${expanded && html`<div className="dl-vignette" aria-hidden="true" />`}
      </div>

      <div className="ap-rail-footer" role="group" aria-label=${resolveCopy({ ko: '시스템', en: 'System' }, lang)}>
        ${FOOTER_NAV.map((item) => {
          const isActive = route.workspace === item.id
          return renderNavItem(item, isActive, expanded, null, isRouteLockedForSession(item.access, session), lang)
        })}
      </div>
    </nav>
  `
}
