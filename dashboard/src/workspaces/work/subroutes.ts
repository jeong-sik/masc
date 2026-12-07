import { createPreloadableLazy } from '../../lib/lazy-component'
import type { WorkspaceViewProps } from '../types'
import { startGoalsTabReads, type GoalsTabProps } from './goals-tab-reads'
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
  // The Goals tab's reads start with its code, so neither waits for the
  // other. A session that may not read the member workspace starts no read.
  if (tab === 'goals') void startGoalsTabReads('route')
  return workTabs[tab].preload()
}
