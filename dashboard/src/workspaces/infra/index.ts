import { useEffect } from 'react'
import { html } from '../../lib/html'
import { DiskTab } from './disk-tab'
import { preloadHostStorageObservables } from './host-storage-card'
import { LogsTab } from './logs-tab'
import { SandboxesTab } from './sandboxes-tab'
import {
  normalizeInfraSubroute,
  type InfraSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
} from './types'

export {
  normalizeInfraSubroute,
  type InfraSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
}

export function InfraWorkspace(props: WorkspaceViewProps) {
  const active = normalizeInfraSubroute(props.subroute)

  useEffect(() => {
    if (active === 'disk') {
      preloadHostStorageObservables()
    }
  }, [active])

  switch (active) {
    case 'sandboxes':
      return html`<${SandboxesTab} ...${props} />`
    case 'disk':
      return html`<${DiskTab} ...${props} />`
    case 'logs':
      return html`<${LogsTab} ...${props} />`
  }
}

export default InfraWorkspace
