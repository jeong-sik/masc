import { html } from '../../lib/html'
import { Suspense, useEffect, useState } from 'react'
import { sessionEpoch } from '../../core'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { MUSIC_STUDIO_SEGMENT } from '../../routes/paths'
import { WorkspaceLoading } from '../workspace-loading'
import { EfficiencyTab } from './efficiency-tab'
import { LanesTab } from './lanes-tab'
import type { MusicStudioProps } from './music-studio'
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

// The studio loads the score engine, so it loads only when its address opens.
const MusicStudio = createPreloadableLazy<MusicStudioProps>(
  async () => (await import('./music-studio')).MusicStudio,
)

// Keep AddonsTab dynamically imported here too (matching lanes/index.ts) so
// Vite/Rollup never emits a mixed static/dynamic import chunk warning.
const AddonsTab = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('./addons-tab')).AddonsTab,
)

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
      return props.entityTab === MUSIC_STUDIO_SEGMENT && props.entityId !== undefined
        ? html`
          <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
            <${MusicStudio.Component} route=${props.route} installationId=${props.entityId} />
          <//>
        `
        : html`
          <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
            <${AddonsTab.Component} ...${props} />
          <//>
        `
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
