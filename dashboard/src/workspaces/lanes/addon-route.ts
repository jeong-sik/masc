import { Suspense } from 'react'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { MUSIC_STUDIO_SEGMENT } from '../../routes/paths'
import type { WorkspaceViewProps } from '../types'
import { WorkspaceLoading } from '../workspace-loading'
import type { MusicStudioProps } from '../runtime/music-studio'

const rack = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('../runtime/addons-tab')).AddonsTab,
)
const studio = createPreloadableLazy<MusicStudioProps>(
  async () => (await import('../runtime/music-studio')).MusicStudio,
)

type Destination = Pick<WorkspaceViewProps, 'entityId' | 'entityTab'>

function studioInstallation(target: Destination): string | undefined {
  return target.entityTab === MUSIC_STUDIO_SEGMENT ? target.entityId : undefined
}

// Both targets keep their own stable preload function. Moving between
// installations reuses the editor without warming the rack as a side effect.
export function addonView(target: Destination = {}) {
  return studioInstallation(target) === undefined ? rack : studio
}

export function AddonRoute(props: WorkspaceViewProps) {
  const id = studioInstallation(props)
  return html`
    <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
      ${id === undefined
        ? html`<${rack.Component} ...${props} subroute="addons" />`
        : html`<${studio.Component} route=${props.route} installationId=${id} />`}
    <//>
  `
}
