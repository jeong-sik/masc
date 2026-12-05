/**
 * 6-Trunk Collapsible Labeled Rail (`Proposal A+` Locked Spec #30).
 *
 * - `[b]` toggle (`208px` expanded ↔ `56px` collapsed).
 * - Auto-collapses at `<=1440px` whenever Quick-Peek Drawer / Overlay opens.
 * - 6 L0 Trunks (`1 Pulse`, `2 Work`, `3 Knowledge`, `4 Keepers`, `5 Runtime`, `6 Infra`)
 *   + ONLY 2 Rail Footer anchors (`Settings [,]`, `Account`).
 * - Declarative RBAC gating: displays explicit lock signifiers (`data-rbac-locked="true"`)
 *   distinguishing Admin-only routes (`/infra/*`, `/settings`) from member routes
 *   (locked for `player`) without firing speculative 403 fetches.
 */

import { html } from 'htm/preact'
import type { VNode } from 'preact'
import { authSession, canAccessMemberWorkspace } from '../core/auth'
import { focusNavigationControl } from '../lib/keyboard'
import {
  FOOTER_NAV,
  TRUNK_NAV,
  currentRoute,
  isRouteLockedForSession,
  navigate,
  type WorkspaceNavDef,
} from '../routes/router'
import { preloadWorkspace } from '../workspaces/registry'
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
  activeWorkspace: string,
  expanded: boolean,
  badgeText: string | null,
  badgeLabel: string | null,
  locked: boolean,
): VNode {
  const isActive = activeWorkspace === item.id
  const badge = item.id === 'work' ? badgeText : null
  const lockReason = item.access === 'admin' ? '관리자 전용' : '멤버 전용'
  const baseTooltip = locked
    ? `${item.label} (${lockReason})`
    : item.shortcut
      ? `${item.label} [${item.shortcut}]`
      : item.label
  const tooltip = !locked && badge !== null && badgeLabel
    ? `${baseTooltip} · ${badgeLabel}`
    : baseTooltip

  return html`
    <a
      key=${item.id}
      href=${`#${item.defaultPath}`}
      class=${`ap-rail-item${isActive ? ' is-active' : ''}${locked ? ' is-locked' : ''}`}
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
      onClick=${(event: MouseEvent) => {
        if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
        event.preventDefault()
        navigate(item.defaultPath)
      }}
    >
      <span class="ap-rail-icon">
        <${ShellIcon} name=${iconForWorkspace(item.id)} size=${16} />
      </span>
      ${expanded && html`
        <span class="ap-rail-label">${item.label}</span>
      `}
      ${locked && html`
        <span class="ap-rail-lock" aria-label=${lockReason} title=${lockReason}>
          <${ShellIcon} name="lock" size=${12} />
        </span>
      `}
      ${!locked && badge !== null && html`
        <span
          class="ap-rail-badge tnum"
          aria-label=${badgeLabel ?? undefined}
          title=${badgeLabel ?? undefined}
        >${badge}</span>
      `}
      ${expanded && !locked && badge === null && item.shortcut && html`
        <kbd class="ap-rail-kbd">${item.shortcut}</kbd>
      `}
    </a>
  `
}

export function NavRail(): VNode {
  const expanded = railExpanded.value
  const route = currentRoute.value
  const session = authSession.value
  const pending = inboxPendingCount.value
  const pendingUnchecked = canAccessMemberWorkspace(session) && inboxUncheckedSources.value.length > 0
  const workBadge = formatInboxBadge(pending, pendingUnchecked)
  const workBadgeLabel = pendingUnchecked
    ? `Inbox ${formatInboxPendingCount(pending, true)}`
    : `Inbox ${pending}건 대기 중`

  return html`
    <nav
      class="ap-rail"
      aria-label="주 탐색"
      data-expanded=${expanded ? 'true' : 'false'}
    >
      <div class="ap-rail-brand">
        <a
          href="#/pulse"
          class="ap-brand-link"
          aria-label="MASC 홈 (Pulse)"
          onClick=${(event: MouseEvent) => {
            if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
            event.preventDefault()
            navigate(ROUTE.pulse)
          }}
        >
          <span class="ap-brand-mark" aria-hidden="true">M</span>
          ${expanded && html`<span class="ap-brand-name">MASC</span>`}
        </a>
        <button
          type="button"
          class="ap-rail-toggle"
          aria-label=${expanded ? '사이드바 접기 [b]' : '사이드바 펼치기 [b]'}
          aria-expanded=${expanded ? 'true' : 'false'}
          title=${expanded ? '사이드바 접기 [b]' : '사이드바 펼치기 [b]'}
          onClick=${toggleRail}
        >
          <${ShellIcon} name="sidebar" size=${15} />
        </button>
      </div>

      <div
        class="ap-rail-trunks"
        role="group"
        aria-label="워크스페이스"
        aria-keyshortcuts="ArrowUp ArrowDown Home End"
        onKeyDown=${(event: KeyboardEvent) => focusNavigationControl(event, 'a[data-nav-id]', 'vertical')}
      >
        ${TRUNK_NAV.map((item) =>
          renderNavItem(
            item,
            route.workspace,
            expanded,
            workBadge,
            workBadgeLabel,
            isRouteLockedForSession(item.access, session),
          ),
        )}
      </div>

      <div class="ap-rail-footer" role="group" aria-label="시스템">
        ${FOOTER_NAV.map((item) =>
          renderNavItem(
            item,
            route.workspace,
            expanded,
            null,
            null,
            isRouteLockedForSession(item.access, session),
          ),
        )}
      </div>
    </nav>
  `
}
