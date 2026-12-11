import { describe, expect, it } from 'vitest'
import { resolveRoute } from './router'
import { routedScheduleScope, routedTaskFilter, scheduleHistoryRoute, tasksRouteForFilter } from './work-tasks-view'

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

  it("builds the route that opens one Keeper's whole schedule history, and reads its scope back", () => {
    expect(scheduleHistoryRoute('acme-clerk')).toBe('/work/tasks?view=schedules&keeper=acme-clerk&history=1')
    // A name with the characters a query gives meaning to comes back as it went in.
    const resolved = resolveRoute(scheduleHistoryRoute('acme clerk/ö&x=1'))
    expect(resolved.path).toBe('/work/tasks')
    expect(routedTaskFilter(resolved.query.view)).toBe('schedules')
    expect(routedScheduleScope(resolved.query)).toEqual({ keeper: 'acme clerk/ö&x=1', activeOnly: false })
  })

  it('reads a route that names no scope as the active schedules of every Keeper', () => {
    expect(routedScheduleScope(resolveRoute(tasksRouteForFilter('schedules')).query)).toEqual({ keeper: '', activeOnly: true })
    expect(routedScheduleScope({ history: 'yes' })).toEqual({ keeper: '', activeOnly: true })
  })
})
