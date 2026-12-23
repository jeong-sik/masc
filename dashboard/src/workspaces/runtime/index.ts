import { html } from '../../lib/html'
import { AddonRoute } from '../lanes/addon-route'
import { EfficiencyTab } from './efficiency-tab'
import { JobRunsTab } from './job-runs-tab'
import { PromptsTab } from './prompts-tab'
import { QuotasTab } from './quotas-tab'
import { ToolsTab } from './tools-tab'
import {
  normalizeRuntimeSubroute,
  type RuntimeSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
} from './types'

export {
  normalizeRuntimeSubroute,
  type RuntimeSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
}

export function RuntimeWorkspace(props: WorkspaceViewProps) {
  switch (normalizeRuntimeSubroute(props.subroute)) {
    case 'quotas':
      return html`<${QuotasTab} ...${props} />`
    case 'efficiency':
      return html`<${EfficiencyTab} ...${props} />`
    case 'job-runs':
      return html`<${JobRunsTab} ...${props} />`
    case 'tools':
      return html`<${ToolsTab} ...${props} />`
    case 'prompts':
      return html`<${PromptsTab} ...${props} />`
    case 'addons':
      return html`<${AddonRoute} ...${props} />`
  }
}

export default RuntimeWorkspace
