import { html } from '../../lib/html'
import { Suspense } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { authSession } from '../../core/auth'
import { NAV_ACCESS_COPY, currentUiLang, resolveCopy } from '../../lib/copy'
import { OBSERVABILITY_SUBROUTES, WORKSPACE_NAV_BY_ID, isRouteLockedForSession, isSubtabActive } from '../../routes/router'
import { ShellIcon } from '../../shell/icons'
import '../../shell/shell-ux.css'
import { WorkspaceLoading } from '../workspace-loading'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'
import { normalizeObservabilitySubroute, observabilityViewOf, observabilityViews } from './subroutes'

export type { WorkspaceInspectPayload, WorkspaceViewProps }

function ObservabilityL2Bar({
  active,
  onNavigate,
}: {
  readonly active: string
  readonly onNavigate: (path: string) => void
}) {
  const session = authSession.value
  const lang = currentUiLang()
  const group = WORKSPACE_NAV_BY_ID.observability.subtabs.find((tab) => isSubtabActive(tab, active))
  const segmentIds = group?.activeSubroutes ?? []
  if (segmentIds.length <= 1) return null

  const adminOnlyText = resolveCopy(NAV_ACCESS_COPY.adminOnly, lang)
  const options = segmentIds
    .map((id) => OBSERVABILITY_SUBROUTES.find((item) => item.id === id))
    .filter((item): item is NonNullable<typeof item> => item !== undefined)
    .map((item) => {
      const locked = isRouteLockedForSession(item.access, session)
      return {
        value: item.id,
        label: resolveCopy(item.labelCopy, lang),
        disabled: locked,
        icon: locked
          ? html`<span className="ap-l2-seg-lock" aria-hidden="true"><${ShellIcon} name="lock" size=${11} /></span>`
          : undefined,
        title: locked ? `${resolveCopy(item.labelCopy, lang)} (${adminOnlyText})` : undefined,
        testId: `obs-l2-${item.id}`,
      }
    })

  return html`
    <div className="ap-l2-bar" data-testid="observability-l2-bar">
      <${SegmentedControl}
        ariaLabel=${group?.labelCopy ? resolveCopy(group.labelCopy, lang) : group?.label ?? 'Observability'}
        value=${active}
        options=${options}
        onChange=${(nextId: string) => {
          const target = OBSERVABILITY_SUBROUTES.find((item) => item.id === nextId)
          if (!target || isRouteLockedForSession(target.access, authSession.peek())) return
          onNavigate(target.path)
        }}
      />
    </div>
  `
}

export function ObservabilityWorkspace(props: WorkspaceViewProps) {
  const active = normalizeObservabilitySubroute(props.subroute)
  const view = observabilityViewOf(active)
  let body
  if (view === 'pulse') {
    body = html`<${observabilityViews.pulse.Component} ...${props} subroute="overview" />`
  } else if (view === 'infra') {
    body = html`<${observabilityViews.infra.Component} ...${props} subroute=${active} />`
  } else {
    const runtimeSubroute = active === 'model-lanes' ? 'lanes' : active
    body = html`<${observabilityViews.runtime.Component} ...${props} subroute=${runtimeSubroute} />`
  }

  return html`
    <${ObservabilityL2Bar} active=${active} onNavigate=${props.onNavigate} />
    <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
      ${body}
    <//>
  `
}

export default ObservabilityWorkspace
