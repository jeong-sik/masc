import { authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { createPreloadableLazy } from '../../lib/lazy-component'
import type { WorkspaceViewProps } from '../types'
import type { GoalsTabProps } from './goals-tab-reads'
import type { TasksTabProps } from './tasks-tab'

export type WorkSubroute = 'goals' | 'tasks' | 'schedules' | 'inbox' | 'candle'

export function normalizeWorkSubroute(raw: string): WorkSubroute {
  const s = raw.trim().toLowerCase()
  if (s === 'tasks' || s === 'schedules' || s === 'inbox' || s === 'candle' || s === 'goals') return s
  return 'goals'
}

// This module can load before the workspace or session probe finishes. Tab
// implementations mount their authenticated reads only after the route gate.
export const workTabs = {
  goals: createPreloadableLazy<GoalsTabProps>(async () => (await import('./goals-tab')).GoalsTab),
  tasks: createPreloadableLazy<TasksTabProps>(async () => (await import('./tasks-tab')).TasksTab),
  schedules: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./schedules-tab')).SchedulesTab),
  inbox: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./inbox-tab')).InboxTab),
  candle: createPreloadableLazy<WorkspaceViewProps>(async () => (await import('./candle-tab')).CandleTab),
}

export function preloadWorkSubroute(subroute: string): Promise<void> {
  const tab = normalizeWorkSubroute(subroute)
  const code = workTabs[tab].preload()
  if (tab !== 'goals') return code
  // The Goals tab's reads start with its code, so neither waits for the
  // other. Whether the session may read is judged here, at the event, and not
  // when the read module has arrived. A page load calls this while the
  // session is still being probed, so it starts no read and the tab reads
  // when it mounts. A read before the sign-in answer would come before the
  // position the first Observer stream resumes from, and could miss a change.
  if (!canAccessMemberWorkspace(authSession.peek())) return code
  const epoch = currentSessionEpoch()
  // The module that starts the reads holds the query's compiled document. The
  // entry bundle imports this table, so the module is loaded on demand here
  // and not imported: it travels with the Work workspace, which is loaded by
  // the time a pointer can reach the Goals link. A session that changed
  // while it was on its way is not read for.
  const reads = import('./goals-tab-reads').then((module) => {
    if (isEpochCurrent(epoch)) module.preloadGoalsTabReads()
  })
  return Promise.all([reads, code]).then(() => undefined)
}
