import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { extractObserverTopics, observerFrame } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { schedulePagePath } from './schedule-observation'
import { loadSchedulePage } from './schedule-read'
import { loadTaskSources } from './task-sources'

afterEach(() => {
  resourceCache.clearAll()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
})

it('keeps Task reads fresh for schedule changes and still reads both sources for a mixed event', async () => {
  authSession.value = makeSignedInSession({ role: 'worker' })
  const page = schedulePagePath(true, 'reviewer')
  const reads = { planning: 0, execution: 0, schedules: 0 }
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    const url = String(input)
    if (url === page) {
      reads.schedules++
      return Response.json({ status: 'ok', schedule_store_known: true, requests: [] })
    }
    if (url.startsWith('/graphql')) {
      reads.planning++
      return Response.json({ data: { planning: { __typename: 'PlanningSnapshot', goals: [] } } })
    }
    if (url.startsWith('/api/v1/dashboard/execution?')) {
      reads.execution++
      return Response.json({ tasks: [] })
    }
    throw new Error(`Unexpected read ${url}`)
  })
  const read = () => Promise.all([loadTaskSources('sse'), loadSchedulePage(page, 'sse')])
  const announce = (data: object) => resourceCache.invalidateTopics(
    extractObserverTopics(observerFrame('message', JSON.stringify(data))),
  )
  await read()
  for (const topic of ['schedule_store_changed', 'scheduled_automation_changed', 'scheduled_automation', 'schedules']) {
    const previous = reads.schedules
    announce({ type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic })
    await read()
    expect(reads).toEqual({ planning: 1, execution: 1, schedules: previous + 1 })
  }
  announce({ type: 'dataset_invalidation', datasets: ['schedules', 'backlog'] })
  await read()
  expect(reads).toEqual({ planning: 2, execution: 2, schedules: 6 })
  announce({ type: 'task_updated' })
  await read()
  expect(reads).toEqual({ planning: 3, execution: 3, schedules: 6 })
})
