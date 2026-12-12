import type { MouseEvent as ReactMouseEvent, ReactElement } from 'react'
import { authSession, canAccessAdmin } from '../core/auth'
import { html } from '../lib/html'
import { KEEPER_TIMELINE, navigate, type ResolvedRoute } from '../routes/router'
import { preloadEntrySubroute, preloadWorkspace } from '../workspaces/registry'
import { ShellIcon } from './icons'
import { mobileMoreOpen } from './shell-state'

export function isKeeperTimeline(route: ResolvedRoute): boolean {
  return route.workspace === 'keepers' && route.subroute === KEEPER_TIMELINE.id
}

function preloadTimeline(): void {
  if (!canAccessAdmin(authSession.peek())) return
  preloadWorkspace('keepers')
  preloadEntrySubroute('keepers', KEEPER_TIMELINE.id)
}

export function ConnectorTimelineLink({ placement, active }: {
  readonly placement: 'rail' | 'compact' | 'more'
  readonly active: boolean
}): ReactElement {
  const mobile = placement === 'more'
  const item = mobile ? 'ap-more-item ap-touch-target' : 'ap-rail-item'
  return html`
    <a
      href=${'#' + KEEPER_TIMELINE.path}
      className=${`${item} ap-timeline-link${active ? ' is-active' : ''}`}
      data-nav-id=${mobile ? undefined : 'keeper-connectors'}
      aria-current=${active ? 'page' : undefined}
      aria-label=${KEEPER_TIMELINE.label}
      title=${KEEPER_TIMELINE.label}
      onPointerEnter=${preloadTimeline}
      onFocus=${preloadTimeline}
      onClick=${(event: ReactMouseEvent) => {
        if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
        event.preventDefault()
        if (!canAccessAdmin(authSession.peek())) return
        if (mobile) mobileMoreOpen.value = false
        navigate(KEEPER_TIMELINE.path)
      }}
    >
      <span className="ap-rail-icon"><${ShellIcon} name="timeline" size=${16} /></span>
      ${placement !== 'compact' && html`<span className=${mobile ? undefined : 'ap-rail-label'}>${KEEPER_TIMELINE.label}</span>`}
    </a>
  `
}
