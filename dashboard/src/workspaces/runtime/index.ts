import { html } from '../../lib/html'
import { AddonRoute } from '../lanes/addon-route'
import { JobRunsTab } from './job-runs-tab'
import { QuotasTab } from './quotas-tab'
import { ToolsTab } from './tools-tab'
import { UsageTab } from './usage-tab'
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
  const screen = normalizeRuntimeSubroute(props.subroute)
  switch (screen) {
    case 'quotas':
    case 'quotas-limits':
      return html`<${QuotasTab} ...${props} screen=${screen} />`
    case 'usage':
      return html`<${UsageTab} ...${props} />`
    case 'job-runs':
      return html`<${JobRunsTab} ...${props} />`
    case 'tools':
      return html`<${ToolsTab} ...${props} />`
    case 'addons':
      return html`<${AddonRoute} ...${props} />`
  }
}

export default RuntimeWorkspace
