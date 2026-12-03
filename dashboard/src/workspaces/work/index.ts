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
import { createPreloadableLazy } from '../../lib/lazy-component'
import { currentRoute } from '../../routes/router'
import { registerSubroutePreloader } from '../registry'
import { useWorkTaskSources } from './task-sources'
import type { TasksTabProps } from './tasks-tab'
import {
  normalizeWorkSubroute,
  type WorkSubroute,
  type WorkspaceInspectPayload,
  type WorkspaceViewProps,
} from './types'

const goalsTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./goals-tab')).GoalsTab)
const musicTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./music-tab')).MusicTab)
const tasksTab = createPreloadableLazy<TasksTabProps>(async () => (await import('./tasks-tab')).TasksTab)
const inboxTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./inbox-tab')).InboxTab)
const candleTab = createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./candle-tab')).CandleTab)

export function preloadWorkSubroute(subroute: WorkSubroute | string): Promise<void> {
  switch (normalizeWorkSubroute(subroute)) {
    case 'music':
      return musicTab.preload()
    case 'tasks':
      return tasksTab.preload()
    case 'inbox':
      return inboxTab.preload()
    case 'candle':
      return candleTab.preload()
    case 'goals':
      return goalsTab.preload()
  }
}

registerSubroutePreloader('work', (subroute) => {
  void preloadWorkSubroute(subroute).catch(() => {})
})

export type { WorkspaceInspectPayload, WorkspaceViewProps, WorkSubroute }
export * from './types'
export const GoalsTab = goalsTab.Component

export function WorkWorkspace(props: WorkspaceViewProps) {
  const activeTab = normalizeWorkSubroute(props.subroute)
  const tasksSelected = activeTab === 'tasks'
  const epoch = sessionEpoch.value
  // A fresh Observer handshake invalidates reads that preceded it. Choose one
  // owner for this visit. The tab still reads on mount when the stream is offline.
  const readsOwnedByWorkspace = useMemo(
    () => tasksSelected && currentRoute.peek().query.view !== 'schedules' && observerConnected.peek(),
    [tasksSelected, epoch],
  )
  useWorkTaskSources(readsOwnedByWorkspace)

  return html`
    <section class="wk-root" aria-label="Work workspace">
      <div class="wk-body">
        <${Suspense} fallback=${null}>
          ${activeTab === 'goals' && html`<${GoalsTab} key=${epoch} ...${props} />`}
          ${activeTab === 'music' && html`<${musicTab.Component} key=${epoch} ...${props} />`}
          ${activeTab === 'tasks' && html`<${tasksTab.Component} ...${props} readsOwnedByWorkspace=${readsOwnedByWorkspace} />`}
          ${activeTab === 'inbox' && html`<${inboxTab.Component} ...${props} />`}
          ${activeTab === 'candle' && html`<${candleTab.Component} ...${props} />`}
        <//>
      </div>
    </section>
  `
}
