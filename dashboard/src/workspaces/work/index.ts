/**
 * `2 Work` Workspace Entry (`dashboard/src/workspaces/work/index.ts`)
 *
 * L1 subroutes: `goals | tasks | inbox | candle`.
 */

import { html } from 'htm/preact'
import { Suspense } from 'preact/compat'
import { useMemo } from 'preact/hooks'
import './work.css'
import { sessionEpoch } from '../../core/auth'
import { observerConnected } from '../../core/observer'
import { currentRoute } from '../../routes/router'
import { routedTaskFilter } from '../../routes/work-tasks-view'
import { WorkspaceLoading } from '../workspace-loading'
import { useWorkTaskSources } from './task-sources'
import { workTabs } from './subroutes'
import {
  normalizeWorkSubroute,
  type WorkSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
} from './types'

export { preloadWorkSubroute } from './subroutes'

export type { WorkspaceInspectPayload, WorkspaceViewProps, WorkSubroute }
export * from './types'

export function GoalsTab(props: WorkspaceViewProps) {
  return html`
    <${Suspense} fallback=${html`<${WorkspaceLoading} />`}>
      <${workTabs.goals.Component} ...${props} />
    <//>
  `
}

export function WorkWorkspace(props: WorkspaceViewProps) {
  const activeTab = normalizeWorkSubroute(props.subroute)
  const tasksSelected = activeTab === 'tasks'
  const epoch = sessionEpoch.value
  // A fresh Observer handshake invalidates reads that preceded it. Choose one
  // owner for this visit. The tab still reads on mount when the stream is offline.
  const readsOwnedByWorkspace = useMemo(
    () => tasksSelected && routedTaskFilter(currentRoute.peek().query.view) !== 'schedules' && observerConnected.peek(),
    [tasksSelected, epoch],
  )
  useWorkTaskSources(readsOwnedByWorkspace)

  return html`
    <section class="wk-root" aria-label="Work workspace">
      <div class="wk-body">
        ${activeTab === 'goals' ? html`<${GoalsTab} key=${epoch} ...${props} />` : html`
          <${Suspense} fallback=${null}>
            ${activeTab === 'music' && html`<${workTabs.music.Component} key=${epoch} ...${props} />`}
            ${activeTab === 'tasks' && html`<${workTabs.tasks.Component} ...${props} readsOwnedByWorkspace=${readsOwnedByWorkspace} />`}
            ${activeTab === 'inbox' && html`<${workTabs.inbox.Component} ...${props} />`}
            ${activeTab === 'candle' && html`<${workTabs.candle.Component} ...${props} />`}
          <//>
        `}
      </div>
    </section>
  `
}
