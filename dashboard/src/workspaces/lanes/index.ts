import { html } from '../../lib/html'
import { Suspense } from 'react'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { MUSIC_STUDIO_SEGMENT } from '../../routes/paths'
import { WorkspaceLoading } from '../workspace-loading'
import type { WorkspaceInspectPayload, WorkspaceViewProps } from '../types'
import type { MusicStudioProps } from '../runtime/music-studio'
import { WorkflowsTab } from './workflows-tab'
import { preloadWorkflowsTabReads } from './workflows-tab-reads'

const AddonsView = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('../runtime/addons-tab')).AddonsTab,
)
const MusicStudio = createPreloadableLazy<MusicStudioProps>(
  async () => (await import('../runtime/music-studio')).MusicStudio,
)

export type { WorkspaceInspectPayload, WorkspaceViewProps }

export type LanesSubroute = 'workflows' | 'addons'

export function normalizeLanesSubroute(raw: string): LanesSubroute {
  return raw === 'addons' ? 'addons' : 'workflows'
}

export async function preloadLanesSubroute(subroute: string): Promise<void> {
  if (normalizeLanesSubroute(subroute) === 'addons') {
    await AddonsView.preload()
    return
  }
  preloadWorkflowsTabReads()
}

export function LanesWorkspace(props: WorkspaceViewProps) {
  const active = normalizeLanesSubroute(props.subroute)
  if (active === 'addons') {
    return html`
      <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
        ${props.entityTab === MUSIC_STUDIO_SEGMENT && props.entityId !== undefined
          ? html`<${MusicStudio.Component} route=${props.route} installationId=${props.entityId} />`
          : html`<${AddonsView.Component} ...${props} subroute="addons" />`}
      <//>
    `
  }
  return html`<${WorkflowsTab} ...${props} />`
}

export default LanesWorkspace
