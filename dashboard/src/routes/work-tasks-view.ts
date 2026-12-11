// Which Tasks filters a route can open, and the route that opens each.
//
// A link elsewhere names a filter in the route's `view`: the shell's link to
// the schedules, the Pulse row for rejections nobody has answered. The Tasks
// tab reads that `view` back. Both sides take the name from here, so a link
// cannot name a filter the tab does not open.

import { ROUTE } from './paths'

/** The filters a route may name. The tab's other filters are chosen in the
 *  tab only. */
const ROUTED_TASK_FILTERS = ['schedules', 'rejected'] as const

export type RoutedTaskFilter = (typeof ROUTED_TASK_FILTERS)[number]

/** The route that opens Work > Tasks on `filter`. */
export function tasksRouteForFilter(filter: RoutedTaskFilter): string {
  return `${ROUTE.workTasks}?view=${filter}`
}

/** The filter a route's `view` names, or null when it names none of them. */
export function routedTaskFilter(view: string | undefined): RoutedTaskFilter | null {
  return ROUTED_TASK_FILTERS.find((filter) => filter === view) ?? null
}

/** Which schedules the schedule view lists: one Keeper's or every Keeper's
 *  (`keeper` empty), the active ones or the whole history. */
export interface ScheduleViewScope {
  readonly keeper: string
  readonly activeOnly: boolean
}

const SCHEDULE_KEEPER_PARAM = 'keeper'
const SCHEDULE_HISTORY_PARAM = 'history'
const SCHEDULE_HISTORY_ON = '1'

/** The route that opens the schedule view on every schedule that wakes
 *  `keeper`, the finished and cancelled ones included. */
export function scheduleHistoryRoute(keeper: string): string {
  const scope = new URLSearchParams({ [SCHEDULE_KEEPER_PARAM]: keeper, [SCHEDULE_HISTORY_PARAM]: SCHEDULE_HISTORY_ON })
  return `${tasksRouteForFilter('schedules')}&${scope.toString()}`
}

/** The scope a route's query names. A route that names none opens the active
 *  schedules of every Keeper, which is where the schedule view starts. */
export function routedScheduleScope(query: Readonly<Record<string, string>>): ScheduleViewScope {
  return {
    keeper: query[SCHEDULE_KEEPER_PARAM] ?? '',
    activeOnly: query[SCHEDULE_HISTORY_PARAM] !== SCHEDULE_HISTORY_ON,
  }
}
