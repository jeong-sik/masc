import { describe, expect, it } from 'vitest'
import { resolveRoute, routeAddress, ROUTE_MANIFEST, WORKSPACE_NAV } from './router'
import { routedScheduleScope, routedTaskFilter, scheduleHistoryRoute, schedulesRoute, tasksRouteForFilter } from './work-tasks-view'

describe('Work routes', () => {
  it('opens Tasks and schedules independently from the Work tabs and the command palette', () => {
    const tabs = WORKSPACE_NAV.find(item => item.id === 'work')!.subtabs
    for (const subroute of ['tasks', 'schedules']) {
      const tab = tabs.find(item => item.id === subroute)!
      const command = ROUTE_MANIFEST.find(item => item.workspace === 'work' && item.subroute === subroute)!
      expect(resolveRoute(tab.path)).toMatchObject({ workspace: 'work', subroute, access: 'member' })
      expect(command.path).toBe(tab.path)
    }
    for (const keyword of ['schedule', '예약', '일정', 'cron']) {
      const routes = ROUTE_MANIFEST.filter(item => item.workspace === 'work' && item.keywords.includes(keyword))
      expect(routes.map(item => item.path)).toEqual(['/work/schedules'])
    }
  })

  it('keeps rejection links on Tasks', () => {
    const route = resolveRoute(tasksRouteForFilter('rejected'))
    expect(route.path).toBe('/work/tasks')
    expect(routedTaskFilter(route.query.view)).toBe('rejected')
    for (const view of [undefined, '', 'active', 'Rejected', 'schedules']) expect(routedTaskFilter(view)).toBeNull()
  })

  it('opens existing bookmarks on the schedule tab, retaining scope and dropping only the view selector', () => {
    for (const address of ['#/work/tasks?view=schedules', '/tasks?view=schedules', '#/schedule', '/work/schedules']) {
      const route = resolveRoute(address)
      expect(routeAddress(route)).toBe('/work/schedules')
      expect(routedScheduleScope(route.query)).toEqual({ keeper: '', activeOnly: true })
    }
    const old = resolveRoute('#/work/tasks?view=schedules&keeper=acme%2F2026&history=1')
    expect(routeAddress(old)).toBe(scheduleHistoryRoute('acme/2026'))
    expect(routedScheduleScope(old.query)).toEqual({ keeper: 'acme/2026', activeOnly: false })
    expect(routedScheduleScope({ history: 'yes' }).activeOnly).toBe(true)
  })

  it('round-trips scope, including reserved characters, and binds a notification to the instance', () => {
    const keeper = 'acme clerk/ö&x=1'
    for (const activeOnly of [true, false]) {
      const scope = { keeper, activeOnly }
      expect(routedScheduleScope(resolveRoute(schedulesRoute(scope)).query)).toEqual(scope)
    }
    const route = resolveRoute(scheduleHistoryRoute(keeper, { scheduleId: 'am / ?', scheduleInstanceId: 'one&two' }))
    expect(route).toMatchObject({ subroute: 'schedules', entityId: 'am / ?', query: { keeper, history: '1', instance: 'one&two' } })
    expect(scheduleHistoryRoute(null, { scheduleId: 'unknown', scheduleInstanceId: null })).toBe('/work/schedules?history=1')
  })
})
