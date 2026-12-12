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

const active = { schedule_id: 'daily', schedule_instance_id: 'run-1', status: 'scheduled' }
const delivered = { ...active, last_wake: { attempt_id: 'a1', status: 'succeeded', finished_at: 1_796_960_000 } }

function scheduleReader() {
  authSession.value = makeSignedInSession()
  let page: object
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    if (String(input).includes('/scheduled-automation?active_only=true')) {
      return Response.json({ status: 'ok', schedule_store_known: true, requests: [], ...page })
    }
    return Response.json({ posts: [], tasks: [], asks: [] })
  }))
  return async (next: object) => {
    page = next
    await refreshNotifications('manual')
    return shellNotifications.value.map(item => item.id).sort()
  }
}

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
  const read = scheduleReader()
  await read({ requests: [active] })
  expect(await read(partial)).toEqual([])

  // Only the next complete list proves the schedule ended.
  expect(await read({ requests: [], request_count: 0, truncated: false, next_cursor: null }))
    .toEqual(['schedule:end:daily:run-1'])
})

it('reports visible deliveries and failures on a partial page, keeping absent schedules until a full read', async () => {
  const read = scheduleReader()
  const other = { schedule_id: 'weekly', schedule_instance_id: 'run-2', status: 'scheduled' }
  const partial = { truncated: true, next_cursor: 'next', request_count: 2 }
  await read({ requests: [active, other] })
  expect(await read({ ...partial, requests: [delivered] })).toEqual(['schedule:run:run-1:a1:delivered'])
  const failed = { ...other, last_wake: { attempt_id: 'b1', status: 'failed' } }
  expect(await read({ ...partial, requests: [failed] })).toEqual([
    'schedule:run:run-1:a1:delivered', 'schedule:run:run-2:b1:failed',
  ])
  expect(await read({ requests: [failed] })).toEqual([
    'schedule:end:daily:run-1', 'schedule:run:run-1:a1:delivered', 'schedule:run:run-2:b1:failed',
  ])
})

it.each([
  { payload_target_selector: 'keeper:other' },
  { active_only_selector: false },
  { page_cursor: 'later' },
])('ignores even visible transitions in a different schedule selection %j', async (selection) => {
  const read = scheduleReader()
  await read({ requests: [active] })
  expect(await read({ ...selection, requests: [delivered] })).toEqual([])
  expect(await read({ requests: [delivered] })).toEqual(['schedule:run:run-1:a1:delivered'])
})
