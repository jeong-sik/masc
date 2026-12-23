import { html } from '../../lib/html'
import { useEffect, useState } from 'react'
import { sessionEpoch } from '../../core'
import { AddonRoute } from '../lanes/addon-route'
import { EfficiencyTab } from './efficiency-tab'
import { LanesTab } from './lanes-tab'
import { PromptsTab } from './prompts-tab'
import { QuotasTab } from './quotas-tab'
import { RuntimeConfigTab } from './runtime-config-tab'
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

function renderRuntimeTab(active: RuntimeSubroute, props: WorkspaceViewProps) {
  switch (active) {
    case 'quotas':
      return html`<${QuotasTab} ...${props} />`
    case 'efficiency':
      return html`<${EfficiencyTab} ...${props} />`
    case 'lanes':
      return html`<${LanesTab} ...${props} />`
    case 'config':
      return null
    case 'tools':
      return html`<${ToolsTab} ...${props} />`
    case 'prompts':
      return html`<${PromptsTab} ...${props} />`
    case 'addons':
      return html`<${AddonRoute} ...${props} />`
  }
}

export function RuntimeWorkspace(props: WorkspaceViewProps) {
  const active = normalizeRuntimeSubroute(props.subroute)
  const epoch = sessionEpoch.value
  const [configEpoch, setConfigEpoch] = useState<number | null>(null)
  useEffect(() => {
    if (active === 'config') setConfigEpoch(epoch)
  }, [active, epoch])

  return html`
    ${renderRuntimeTab(active, props)}
    ${(configEpoch === epoch || active === 'config') && html`
      <div hidden=${active !== 'config'}><${RuntimeConfigTab} route=${props.route} /></div>
    `}
  `
}

export default RuntimeWorkspace
