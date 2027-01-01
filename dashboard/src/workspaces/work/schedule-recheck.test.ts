// @vitest-environment happy-dom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { pruneSchedules } from '../../api/dashboard-schedule'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { mutationOutbox } from '../../core/mutation-outbox'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { gqlScheduleRequest, gqlScheduledAutomationDetailData, gqlScheduledAutomationPageData } from '../../test-support/gate-graphql'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { schedulePagePath } from './schedule-observation'
import { loadScheduleDetail, loadSchedulePage } from './schedule-read'
import { writeSchedule } from './schedule-write'

const active = schedulePagePath(true, '')
const history = schedulePagePath(false, '')
const selected = { kind: 'selected', scheduleId: 'all_terminal', instanceId: 'i:1' } as const
const all = { kind: 'all_terminal' } as const
const row = (overrides: Record<string, unknown> = {}) =>
  gqlScheduleRequest({ scheduleId: selected.scheduleId, scheduleInstanceId: selected.instanceId, ...overrides })
const terminal = row({ status: 'CANCELLED' })

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  mutationOutbox.clearAll()
})

afterEach(() => {
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  mutationOutbox.clearAll()
  resetAuthStateForTests()
})

it.each(['confirmed', 'other schedule', 'other tool', 'unknown'])(
  'allows editing after a matching pre-effect refusal only (%s)', async condition => {
    const args = { schedule_id: 'first', keeper_name: 'reviewer', message: 'Original',
      recurrence_kind: 'one_shot', due_at_iso: '2030-01-01T00:00:00Z' }
    const writes: unknown[] = []
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (_input, init) => {
      const body = JSON.parse(String(init?.body))
      writes.push(body)
      return Response.json({ ok: false, message: 'too early', data: { status: 'error', error_kind: 'due_already_past' },
        schedule_creation: {
          schedule_id: condition === 'other schedule' ? 'second' : args.schedule_id,
          tool_name: condition === 'other tool' ? 'masc_schedule_lane_act_create' : 'masc_schedule_create',
          effect_disposition: condition === 'unknown' ? 'effect_outcome_unknown' : 'proven_pre_effect',
        },
      }, { status: 400 })
    }))
    expect((await writeSchedule('create', null, args)).ok).toBe(false)
    const later = { ...args, due_at_iso: '2031-01-01T00:00:00Z' }
    expect((await writeSchedule('create', null, later)).ok).toBe(false)
    expect(writes).toEqual(condition === 'confirmed' ? [args, later] : [args])
  })

it('does not repeat a creation even if its terminal row has already been removed', async () => {
  const requests: string[] = []
  const args = { schedule_id: 'removed', keeper_name: 'reviewer', message: 'Original',
    recurrence_kind: 'one_shot', due_at_iso: '2030-01-01T00:00:00Z' }
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    if (parseGraphqlRequest(input, init)) {
      return Response.json({ data: gqlScheduledAutomationPageData([], { activeOnlySelector: false }) })
    }
    const body = JSON.parse(String(init?.body))
    if (String(input).endsWith('/mcp')) {
      requests.push(body.params.name)
      expect(body.params.arguments).toEqual({ schedule_id: args.schedule_id })
      return Response.json({ jsonrpc: '2.0', id: body.id, result: {
        isError: true, content: [{ type: 'text', text: 'No longer retained' }],
      } })
    }
    requests.push('create')
    throw new TypeError('Lost reply')
  }))
  expect((await writeSchedule('create', null, args)).ok).toBe(false)
  await loadSchedulePage(history, 'manual')
  expect((await writeSchedule('create', null, { ...args, message: 'Changed' })).ok).toBe(false)
  expect(requests).toEqual(['create'])
  for (let attempt = 0; attempt < 2; attempt++) {
    expect((await writeSchedule('create', null, args)).ok).toBe(false)
  }
  expect(requests).toEqual(['create', 'masc_schedule_get', 'masc_schedule_get'])
})

it('requires a new observation of the same live instance for an uncertain cancellation', async () => {
  let rows = [row()]
  let writes = 0
  const reads: (RequestCache | undefined)[] = []
  const reason = 'finished early'
  const cancelled_by = { id: 'operator', kind: 'human_operator' }
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const query = parseGraphqlRequest(input, init)
    if (query) {
      reads.push(init?.cache)
      if (query.op === 'ScheduledAutomationDetailQuery') {
        return Response.json({ data: gqlScheduledAutomationDetailData(rows[0]!) })
      }
      return Response.json({ data: gqlScheduledAutomationPageData(rows) })
    }
    writes++
    if (writes === 1) return Response.json({ ok: true, data: {} })
    const schedule = {
      schedule_id: selected.scheduleId, schedule_instance_id: selected.instanceId, status: 'cancelled',
      cancelled_at: 120, cancellation: { reason, cancelled_by }, next_due_at: null,
    }
    return Response.json({ ok: true, data: { status: 'ok', schedule, reason, cancelled_by } },
      { status: writes === 2 ? 202 : 200 })
  }))
  const initial = await loadSchedulePage(active, 'manual')
  if (initial?.kind !== 'value' || initial.data.state !== 'available') throw new Error('missing page')
  const original = initial.data.rows[0]!
  const cancel = () => writeSchedule('cancel', original, { reason })
  expect((await cancel()).ok).toBe(false)
  await loadSchedulePage(active, 'mount')
  expect(reads).toHaveLength(1)
  for (rows of [[], [row({ scheduleId: 'other' })], [row({ scheduleInstanceId: 'i:2' })],
    [row({ scheduleInstanceId: 'i:1 ' })], [terminal], [row({ status: 'RUNNING' })], [row(), row()]]) {
    await loadSchedulePage(active, 'manual')
    expect((await cancel()).ok).toBe(false)
    expect(writes).toBe(1)
  }
  rows = [row()]
  await loadSchedulePage(active, 'manual')
  expect((await cancel()).ok).toBe(false)
  expect((await cancel()).ok).toBe(false)
  expect(writes).toBe(2)
  await loadScheduleDetail('history', selected.scheduleId, selected.instanceId, 'manual')
  expect(reads.slice(1).every(cache => cache === 'no-store')).toBe(true)
  expect(writes).toBe(2)
  expect(await cancel()).toMatchObject({ ok: true, value: { timing: 'cancelled' } })
  expect(writes).toBe(3)
})

it.each([202, 400])('rechecks selected and whole history independently after HTTP %i, even for a schedule named all_terminal', async status => {
  const scopes: string[] = []
  let answer = gqlScheduledAutomationPageData([])
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    if (parseGraphqlRequest(input, init)) return Response.json({ data: answer })
    const query = new URL(String(input), 'http://localhost').searchParams
    const one = query.has('schedule_id')
    scopes.push(one ? 'one' : 'all')
    if (scopes.length <= 2 && status === 400) return Response.json({ error: 'ledger write failed' }, { status })
    return Response.json({
      ok: true, scope: one ? 'selected' : 'all_terminal', pruned_count: 1, pruned_wake_count: 0,
      ...(one && { schedule_id: selected.scheduleId, schedule_instance_id: selected.instanceId }),
    }, { status: scopes.length <= 2 ? status : 200 })
  }))
  await expect(pruneSchedules(all)).rejects.toThrow()
  await expect(pruneSchedules(selected)).rejects.toThrow()
  expect(scopes).toEqual(['all', 'one'])
  for (const patch of [
    { activeOnlySelector: true }, { payloadTargetSelector: 'keeper:other' }, { pageCursor: 'earlier' },
    { requestCount: 3 }, { requestCount: -1 }, { requestCount: null }, { nextCursor: 'missing' },
  ]) {
    answer = gqlScheduledAutomationPageData([terminal], { activeOnlySelector: false, ...patch })
    await loadSchedulePage(history, 'manual')
    await expect(pruneSchedules(all)).rejects.toThrow()
    await expect(pruneSchedules(selected)).rejects.toThrow()
    expect(scopes).toHaveLength(2)
  }
  answer = gqlScheduledAutomationPageData([terminal], {
    activeOnlySelector: false, requestCount: 3, truncated: true, nextCursor: 'later',
  })
  await loadSchedulePage(history, 'manual')
  await expect(pruneSchedules(all)).rejects.toThrow()
  await expect(pruneSchedules(selected)).resolves.toMatchObject({ pruned_count: 1 })
  answer = gqlScheduledAutomationPageData([], { activeOnlySelector: false })
  await loadSchedulePage(history, 'manual')
  await expect(pruneSchedules(all)).resolves.toMatchObject({ pruned_count: 1 })
  expect(scopes).toEqual(['all', 'one', 'one', 'all'])
})
