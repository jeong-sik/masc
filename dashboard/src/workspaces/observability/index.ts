import { html } from '../../lib/html'
import { Suspense } from 'react'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { WorkspaceLoading } from '../workspace-loading'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'

const PulseView = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('../pulse/index')).PulseWorkspace,
)
const RuntimeView = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('../runtime/index')).RuntimeWorkspace,
)
const InfraView = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('../infra/index')).InfraWorkspace,
)

export type { WorkspaceInspectPayload, WorkspaceViewProps }

export type ObservabilitySubroute =
  | 'pulse'
  | 'quotas'
  | 'efficiency'
  | 'model-lanes'
  | 'tools'
  | 'prompts'
  | 'config'
  | 'sandboxes'
  | 'repos'
  | 'logs'

export function normalizeObservabilitySubroute(raw: string): ObservabilitySubroute {
  switch (raw) {
    case 'quotas':
    case 'efficiency':
    case 'model-lanes':
    case 'tools':
    case 'prompts':
    case 'config':
    case 'sandboxes':
    case 'repos':
    case 'logs':
      return raw
    default:
      return 'pulse'
  }
}

export async function preloadObservabilitySubroute(subroute: string): Promise<void> {
  const active = normalizeObservabilitySubroute(subroute)
  if (active === 'pulse') {
    await PulseView.preload()
  } else if (active === 'sandboxes' || active === 'repos' || active === 'logs') {
    await InfraView.preload()
  } else {
    await RuntimeView.preload()
  }
}

export function ObservabilityWorkspace(props: WorkspaceViewProps) {
  const active = normalizeObservabilitySubroute(props.subroute)
  let body
  if (active === 'pulse') {
    body = html`<${PulseView.Component} ...${props} subroute="overview" />`
  } else if (active === 'sandboxes' || active === 'repos' || active === 'logs') {
    body = html`<${InfraView.Component} ...${props} subroute=${active} />`
  } else {
    const runtimeSubroute = active === 'model-lanes' ? 'lanes' : active
    body = html`<${RuntimeView.Component} ...${props} subroute=${runtimeSubroute} />`
  }

  return html`
    <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
      ${body}
    <//>
  `
}

export default ObservabilityWorkspace
