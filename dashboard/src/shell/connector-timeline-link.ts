import type { MouseEvent as ReactMouseEvent, ReactElement } from 'react'
import { authSession, canAccessMemberWorkspace } from '../core/auth'
import { NAV_ACCESS_COPY, currentUiLang, resolveCopy } from '../lib/copy'
import { html } from '../lib/html'
import { KEEPER_TIMELINE, navigate } from '../routes/router'
import { preloadEntrySubroute, preloadWorkspace } from '../workspaces/registry'
import { ShellIcon } from './icons'
import { mobileMoreOpen } from './shell-state'

function preloadTimeline(): void {
  if (!canAccessMemberWorkspace(authSession.peek())) return
  preloadWorkspace('keepers')
  preloadEntrySubroute('keepers', KEEPER_TIMELINE.id, 'link_reached')
}

export function ConnectorTimelineLink({ placement, active }: {
  readonly placement: 'rail' | 'compact' | 'more'
  readonly active: boolean
}): ReactElement {
  const mobile = placement === 'more'
  const item = mobile ? 'ap-more-item ap-touch-target' : 'ap-rail-item'
  const label = resolveCopy(NAV_ACCESS_COPY.connectorTimeline, currentUiLang())
  return html`
    <a
      href=${'#' + KEEPER_TIMELINE.path}
      className=${`${item} ap-timeline-link${active ? ' is-active' : ''}`}
      data-nav-id=${mobile ? undefined : 'keeper-connectors'}
      aria-current=${active ? 'page' : undefined}
      aria-label=${label}
      title=${label}
      onPointerEnter=${preloadTimeline}
      onFocus=${preloadTimeline}
      onClick=${(event: ReactMouseEvent) => {
        if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
        event.preventDefault()
        if (!canAccessMemberWorkspace(authSession.peek())) return
        if (mobile) mobileMoreOpen.value = false
        navigate(KEEPER_TIMELINE.path)
      }}
    >
      <span className="ap-rail-icon"><${ShellIcon} name="timeline" size=${16} /></span>
      ${placement !== 'compact' && html`<span className=${mobile ? undefined : 'ap-rail-label'}>${label}</span>`}
    </a>
  `
}
