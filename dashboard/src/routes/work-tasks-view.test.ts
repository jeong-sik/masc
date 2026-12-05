import { describe, expect, it } from 'vitest'
import { resolveRoute } from './router'
import { routedTaskFilter, tasksRouteForFilter } from './work-tasks-view'

describe('routes/work-tasks-view', () => {
  it('builds the route that opens Work > Tasks on a filter', () => {
    expect(tasksRouteForFilter('schedules')).toBe('/work/tasks?view=schedules')
    expect(tasksRouteForFilter('rejected')).toBe('/work/tasks?view=rejected')
  })

  it('reads back the filter its own route names, through the router', () => {
    for (const filter of ['schedules', 'rejected'] as const) {
      const resolved = resolveRoute(tasksRouteForFilter(filter))
      expect(resolved.path).toBe('/work/tasks')
      expect(routedTaskFilter(resolved.query.view)).toBe(filter)
    }
  })

  it('reads a view that names no routed filter, and a route with none, as no filter', () => {
    expect(routedTaskFilter(undefined)).toBeNull()
    expect(routedTaskFilter('')).toBeNull()
    expect(routedTaskFilter('active')).toBeNull()
    expect(routedTaskFilter('Rejected')).toBeNull()
    expect(routedTaskFilter(resolveRoute('/work/tasks').query.view)).toBeNull()
  })
})
