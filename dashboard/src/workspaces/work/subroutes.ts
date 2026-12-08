import { createPreloadableLazy } from '../../lib/lazy-component'
import type { WorkspaceViewProps } from '../types'
import type { GoalsTabProps } from './goals-tab-reads'
import type { TasksTabProps } from './tasks-tab'

export type WorkSubroute = 'goals' | 'tasks' | 'inbox' | 'candle'

export function normalizeWorkSubroute(raw: string): WorkSubroute {
  const s = raw.trim().toLowerCase()
  if (s === 'tasks' || s === 'inbox' || s === 'candle' || s === 'goals') return s
  return 'goals'
}

// This module can load before the workspace or session probe finishes. Tab
// implementations mount their authenticated reads only after the route gate.
export const workTabs = {
  goals: createPreloadableLazy<GoalsTabProps>(async () => (await import('./goals-tab')).GoalsTab),
  tasks: createPreloadableLazy<TasksTabProps>(async () => (await import('./tasks-tab')).TasksTab),
  inbox: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./inbox-tab')).InboxTab),
  candle: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./candle-tab')).CandleTab),
}

export function preloadWorkSubroute(subroute: string): Promise<void> {
  const tab = normalizeWorkSubroute(subroute)
  const code = workTabs[tab].preload()
  if (tab !== 'goals') return code
  // The Goals tab's reads start with its code, so neither waits for the
  // other. A session that may not read the member workspace starts no read,
  // and that includes a page load, where this runs while the session is still
  // being probed: the tab then reads when it mounts. Starting earlier there
  // would read before the Observer stream's first handshake, which
  // invalidates every read that preceded it.
  //
  // The module that starts them holds the query's compiled document. The
  // entry bundle imports this table, so the module is loaded on demand here
  // and not imported: it travels with the Work workspace, which is loaded by
  // the time a pointer can reach the Goals link.
  const reads = import('./goals-tab-reads').then((module) => {
    module.preloadGoalsTabReads()
  })
  return Promise.all([reads, code]).then(() => undefined)
}
