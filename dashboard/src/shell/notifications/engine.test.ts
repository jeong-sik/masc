import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { refreshNotifications, resetNotificationEngine } from './engine'
import { clearShellNotifications, shellNotifications } from './store'

afterEach(() => {
  vi.unstubAllGlobals()
  resetNotificationEngine()
  clearShellNotifications()
  resourceCache.clearAll()
  resetAuthStateForTests()
})

it.each([
  { truncated: true },
  { next_cursor: 'next' },
  { page_cursor: 'later' },
  { request_count: 1 },
  { fsm: { active_count: 1 } },
  { requests: [{ schedule_id: '' }] },
  { payload_target_selector: 'keeper:other' },
  { active_only_selector: false },
])('keeps the active schedule baseline through an incomplete read %j', async (partial) => {
  authSession.value = makeSignedInSession()
  const active = { schedule_id: 'daily', schedule_instance_id: 'run-1', status: 'scheduled' }
  let page: object = { requests: [active] }
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    if (String(input).includes('/scheduled-automation?active_only=true')) {
      return Response.json({ status: 'ok', schedule_store_known: true, requests: [], ...page })
    }
    return Response.json({ posts: [], tasks: [], asks: [] })
  }))

  await refreshNotifications('manual')
  page = partial
  await refreshNotifications('manual')
  expect(shellNotifications.value).toEqual([])

  // Only the next complete list proves the schedule ended.
  page = { requests: [], request_count: 0, truncated: false, next_cursor: null }
  await refreshNotifications('manual')
  expect(shellNotifications.value.map(item => item.id)).toEqual(['schedule:end:daily:run-1'])
})
