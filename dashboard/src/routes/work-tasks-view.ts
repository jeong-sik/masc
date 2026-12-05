// Which Tasks filters a route can open, and the route that opens each.
//
// A link elsewhere names a filter in the route's `view`: the shell's link to
// the schedules, the Pulse row for rejections nobody has answered. The Tasks
// tab reads that `view` back. Both sides take the name from here, so a link
// cannot name a filter the tab does not open.

import { WORK_TASKS_PATH } from './router'

/** The filters a route may name. The tab's other filters are chosen in the
 *  tab only. */
const ROUTED_TASK_FILTERS = ['schedules', 'rejected'] as const

export type RoutedTaskFilter = (typeof ROUTED_TASK_FILTERS)[number]

/** The route that opens Work > Tasks on `filter`. */
export function tasksRouteForFilter(filter: RoutedTaskFilter): string {
  return `${WORK_TASKS_PATH}?view=${filter}`
}

/** The filter a route's `view` names, or null when it names none of them. */
export function routedTaskFilter(view: string | undefined): RoutedTaskFilter | null {
  return ROUTED_TASK_FILTERS.find((filter) => filter === view) ?? null
}
