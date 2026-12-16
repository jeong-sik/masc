import { html } from '../../lib/html'
import { Suspense } from 'react'
import { WorkspaceLoading } from '../workspace-loading'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'
import { normalizeObservabilitySubroute, observabilityViewOf, observabilityViews } from './subroutes'

export type { WorkspaceInspectPayload, WorkspaceViewProps }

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
    <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
      ${body}
    <//>
  `
}

export default ObservabilityWorkspace
