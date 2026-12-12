import { entityPath, ROUTE } from './paths'

/** A Pulse link can open the Tasks filter for unanswered rejections. */
export function tasksRouteForFilter(filter: 'rejected'): string {
  return `${ROUTE.workTasks}?view=${filter}`
}

export function routedTaskFilter(view: string | undefined): 'rejected' | null {
  return view === 'rejected' ? view : null
}

export interface ScheduleViewScope {
  readonly keeper: string
  readonly activeOnly: boolean
}

interface ScheduleAddress {
  readonly scheduleId: string
  readonly scheduleInstanceId: string | null
}

/** A schedule ID can be reused. Link to an individual record only with its instance. */
export function schedulesRoute(scope: ScheduleViewScope, row?: ScheduleAddress): string {
  const params = new URLSearchParams()
  if (scope.keeper) params.set('keeper', scope.keeper)
  if (!scope.activeOnly) params.set('history', '1')
  if (row?.scheduleInstanceId) {
    params.set('instance', row.scheduleInstanceId)
    return `${entityPath(ROUTE.workSchedules, row.scheduleId)}?${params}`
  }
  return params.size === 0 ? ROUTE.workSchedules : `${ROUTE.workSchedules}?${params}`
}

export function scheduleHistoryRoute(keeper: string | null, row?: ScheduleAddress): string {
  return schedulesRoute({ keeper: keeper ?? '', activeOnly: false }, row)
}

export function routedScheduleScope(query: Readonly<Record<string, string>>): ScheduleViewScope {
  return { keeper: query.keeper ?? '', activeOnly: query.history !== '1' }
}
