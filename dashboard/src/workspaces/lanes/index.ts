import { html } from '../../lib/html'
import { AddonRoute, addonView } from './addon-route'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'
import { WorkflowsTab } from './workflows-tab'
import { preloadWorkflowsTabReads } from './workflows-tab-reads'

export type { WorkspaceInspectPayload, WorkspaceViewProps }

export type LanesSubroute = 'workflows' | 'addons'

export function normalizeLanesSubroute(raw: string): LanesSubroute {
  return raw === 'addons' ? 'addons' : 'workflows'
}

export async function preloadLanesSubroute(subroute: string): Promise<void> {
  if (normalizeLanesSubroute(subroute) === 'addons') {
    await addonView().preload()
    return
  }
  preloadWorkflowsTabReads()
}

export function LanesWorkspace(props: WorkspaceViewProps) {
  const active = normalizeLanesSubroute(props.subroute)
  if (active === 'addons') return html`<${AddonRoute} ...${props} />`
  return html`<${WorkflowsTab} ...${props} />`
}

export default LanesWorkspace
