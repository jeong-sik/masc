import { Suspense } from 'react'
import { html } from '../../lib/html'
import { createPreloadableLazy } from '../../lib/lazy-component'
import { DESIGN_BOARD_SEGMENT, MUSIC_STUDIO_SEGMENT } from '../../routes/paths'
import type { WorkspaceViewProps } from '../types'
import { WorkspaceLoading } from '../workspace-loading'
import type { DesignBoardProps } from '../design-board/design-board'
import type { MusicStudioProps } from '../runtime/music-studio'

const rack = createPreloadableLazy<WorkspaceViewProps>(
  async () => (await import('../runtime/addons-tab')).AddonsTab,
)
const studio = createPreloadableLazy<MusicStudioProps>(
  async () => (await import('../runtime/music-studio')).MusicStudio,
)

const board = createPreloadableLazy<DesignBoardProps>(
  async () => (await import('../design-board/design-board')).DesignBoard,
)

type Destination = Pick<WorkspaceViewProps, 'entityId' | 'entityTab'>

/**
 * The screen of its own that an installation opens, or the rack that shows them all. Each keeps its own stable preload
 * function. Moving between installations reuses the screen without warming the rack as a side effect.
 */
export function addonView({ entityId, entityTab }: Destination = {}) {
  if (entityId === undefined) return rack
  switch (entityTab) {
    case MUSIC_STUDIO_SEGMENT: return studio
    case DESIGN_BOARD_SEGMENT: return board
    default: return rack
  }
}

export function AddonRoute(props: WorkspaceViewProps) {
  const screen = addonView(props)
  return html`
    <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
      ${screen === rack
        ? html`<${rack.Component} ...${props} subroute="addons" />`
        : html`<${screen.Component} route=${props.route} installationId=${props.entityId} />`}
    <//>
  `
}
