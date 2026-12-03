import { createPreloadableLazy } from '../../lib/lazy-component'
import type { WorkspaceViewProps } from '../types'
import type { TasksTabProps } from './tasks-tab'

export type WorkSubroute = 'goals' | 'tasks' | 'inbox' | 'candle' | 'music'

export function normalizeWorkSubroute(raw: string): WorkSubroute {
  const s = raw.trim().toLowerCase()
  if (s === 'music' || s === 'tasks' || s === 'inbox' || s === 'candle' || s === 'goals') return s
  return 'goals'
}

// This module can load before the workspace or session probe finishes. Tab
// implementations mount their authenticated reads only after the route gate.
export const workTabs = {
  goals: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./goals-tab')).GoalsTab),
  tasks: createPreloadableLazy<TasksTabProps>(async () => (await import('./tasks-tab')).TasksTab),
  inbox: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./inbox-tab')).InboxTab),
  candle: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./candle-tab')).CandleTab),
  music: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./music-tab')).MusicTab),
}

export function preloadWorkSubroute(subroute: string): Promise<void> {
  return workTabs[normalizeWorkSubroute(subroute)].preload()
}
