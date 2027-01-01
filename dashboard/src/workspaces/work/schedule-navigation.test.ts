// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { rereadMountedViews } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { currentRoute, navigate, resetRouterForTests, resolveRoute, routeAddress } from '../../routes/router'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationDetailData,
  gqlScheduledAutomationPageData,
} from '../../test-support/gate-graphql'
import { routed } from '../../test-support/routed-screen'
import { SchedulesTab } from './schedules-tab'

const due = Date.parse('2100-01-01T00:00:00Z') / 1000
const row = (id: string, instance: string, title: string) => ({
  due_at: due, next_due_at: due, created_at: due - 1000, requested_at: due - 1001, edited_at: null,
  recurrence: { kind: 'one_shot' }, expires_at: null, cancellation: null, prior_instance_ids: [],
  schedule_id: id, schedule_instance_id: instance, status: 'scheduled', payload_summary: title,
  payload_keeper_name: 'desk', payload_target: 'keeper:desk',
  payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'desk', message: 'Review the ledger.', title } },
})
const first = row('plan', 'first', 'First row')
const linked = row('agenda', 'expected', 'Meeting')
const link = scheduleHistoryRoute('desk', { scheduleId: linked.schedule_id, scheduleInstanceId: linked.schedule_instance_id })
function detail(request: typeof first) {
  return Response.json({ data: gqlScheduledAutomationDetailData(gqlScheduleRequestFromRest(request), []) })
}

let readDetail: () => Response | Promise<Response>
let write: () => Response | Promise<Response>
let page: {
  readonly requests: readonly Record<string, unknown>[]
  readonly requestCount?: number
  readonly nextCursor?: string | null
  readonly truncated?: boolean
}
let calls: Array<{ readonly op: string; readonly vars: Record<string, unknown>; readonly raw: string }>
let writes: Record<string, unknown>[]

function detailCallsFor(id: string) {
  return calls.filter((c) => c.op === 'ScheduledAutomationDetailQuery' && c.vars.scheduleId === id)
}

function pageCallsFor(activeOnly: boolean, payloadTarget: string | null, cursor: string | null = null) {
  return calls.filter((c) =>
    c.op === 'ScheduledAutomationPageQuery'
    && c.vars.activeOnly === activeOnly
    && (c.vars.payloadTarget ?? null) === payloadTarget
    && (c.vars.cursor ?? null) === cursor)
}

function open(path = link) {
  resetRouterForTests(path)
  const route = resolveRoute(path)
  return render(routed(SchedulesTab, { subroute: route.subroute, entityId: route.entityId, onNavigate: navigate, onInspect: vi.fn() }))
}

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  resourceCache.clearAll()
  readDetail = () => detail(linked)
  write = () => Response.json({ ok: true, data: { ...linked, schedule_instance_id: 'edited', edited_at: due - 500 } })
  page = { requests: [first], requestCount: 2, nextCursor: 'more', truncated: true }
  calls = []
  writes = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const raw = String(input)
    const gql = parseGraphqlRequest(input, init)
    if (gql) {
      calls.push({ op: gql.op, vars: gql.vars, raw })
      if (gql.op === 'ScheduledAutomationPageQuery') {
        if (gql.vars.cursor === 'more') {
          return Response.json({
            data: gqlScheduledAutomationPageData([], {
              activeOnlySelector: false,
              payloadTargetSelector: 'keeper:desk',
              pageCursor: 'more',
              requestCount: 1,
              truncated: true,
            }),
          })
        }
        return Response.json({
          data: gqlScheduledAutomationPageData(
            page.requests.map(gqlScheduleRequestFromRest),
            {
              activeOnlySelector: Boolean(gql.vars.activeOnly),
              payloadTargetSelector: typeof gql.vars.payloadTarget === 'string' ? gql.vars.payloadTarget : null,
              requestCount: page.requestCount ?? page.requests.length,
              nextCursor: page.nextCursor ?? null,
              truncated: page.truncated ?? false,
            },
          ),
        })
      }
      if (gql.op === 'ScheduledAutomationDetailQuery') {
        if (gql.vars.scheduleId === first.schedule_id) return detail(first)
        if (gql.vars.scheduleId === linked.schedule_id) return readDetail()
      }
    }
    if (init?.method === 'POST') {
      writes.push(JSON.parse(String(init.body)))
      return write()
    }
    return Response.json({})
  }))
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetAuthStateForTests()
  resetRouterForTests()
})

it('uses the linked definition for notes and drops an unfinished note on selection change', async () => {
  page = { requests: [first, linked] }
  const view = open()
  const toggle = await view.findByRole('button', { name: '예약 메모 보기' })
  expect(writes).toEqual([])
  write = () => Response.json({
    jsonrpc: '2.0', id: writes.at(-1)?.id,
    result: { content: [{ type: 'text', text: JSON.stringify({
      status: 'ok', schedule_id: 'agenda', total_count: 0, limit: 50,
      next_before_note_id: null, has_more_older: false, notes: [],
    }) }] },
  })
  fireEvent.click(toggle)
  await view.findByText('남긴 메모가 없습니다.')
  expect(writes).toMatchObject([{ params: {
    name: 'masc_schedule_notes_list',
    arguments: { schedule_id: 'agenda', expected_schedule_instance_id: 'expected' },
  } }])
  const input = view.getByRole('textbox', { name: '새 메모' })
  fireEvent.change(input, { target: { value: 'For the meeting only' } })
  act(() => { resourceCache.invalidateTopic('schedules') })
  fireEvent.submit(input.closest('form')!)
  expect(writes).toHaveLength(1)
  fireEvent.click(view.getByRole('button', { name: /First row/ }))
  await waitFor(() => expect(view.container.querySelector('.md-detail')?.textContent).toContain('First row'))
  fireEvent.click(await view.findByRole('button', { name: '예약 메모 보기' }))
  await waitFor(() => expect(writes).toHaveLength(2))
  expect(writes[1]).toMatchObject({ params: {
    name: 'masc_schedule_notes_list',
    arguments: { schedule_id: 'plan', expected_schedule_instance_id: 'first' },
  } })
  expect((view.getByRole('textbox', { name: '새 메모' }) as HTMLTextAreaElement).value).toBe('')
  expect(view.queryByText('남긴 메모가 없습니다.')).toBeNull()
})

it('says how a row repeats in words, and nothing for a one-shot', async () => {
  page = {
    requests: [
      { ...first, recurrence_kind: 'interval', recurrence_summary: 'every 1800s', recurrence: { kind: 'interval', interval_sec: 1800 } },
      linked,
    ],
  }
  const view = open('/work/schedules')
  await waitFor(() => expect(view.container.querySelectorAll('.wk-schedule-row')).toHaveLength(2))
  expect([...view.container.querySelectorAll('.wk-schedule-recurrence')].map((label) => label.textContent))
    .toEqual(['30분마다'])
})

it('reads the linked instance outside the first page, retaining it read-only until a refresh settles', async () => {
  const view = open()
  const edit = await view.findByRole('button', { name: '수정' }) as HTMLButtonElement
  expect(detailCallsFor(linked.schedule_id)).toHaveLength(1)
  expect(detailCallsFor(first.schedule_id)).toHaveLength(0)
  expect(calls.some((c) => c.raw.includes('/dashboard/execution') || c.raw.includes('/api/v1/dashboard/scheduled-automation'))).toBe(false)
  let finish!: (reply: Response) => void
  readDetail = () => new Promise(resolve => { finish = resolve })
  act(() => rereadMountedViews())
  await waitFor(() => expect(edit.disabled).toBe(true))
  await waitFor(() => expect(detailCallsFor(linked.schedule_id)).toHaveLength(2))
  expect(view.container.querySelector('.md-detail')?.textContent).toContain('Meeting')
  await act(async () => finish(detail(linked)))
  await waitFor(() => expect(edit.disabled).toBe(false))
  expect(edit.isConnected).toBe(true)
})

it('never substitutes another instance or offers to act on it when a link has expired', async () => {
  const replacement = row(linked.schedule_id, 'new-id', 'Replacement')
  page = { requests: [first, replacement] }
  readDetail = () => detail(replacement)
  const view = open()
  await view.findByText(/예약이 바뀌었습니다/)
  const detailPane = view.container.querySelector('.md-detail')!
  expect(detailPane.textContent).not.toContain('Replacement')
  expect(detailPane.textContent).not.toContain('First row')
  expect(detailPane.querySelector('.wk-schedule-actions')).toBeNull()
  expect(writes).toHaveLength(0)
})

it('opens the same notification again after a different item was selected', async () => {
  page = { requests: [first, linked] }
  const view = open()
  const detailText = () => view.container.querySelector('.md-detail')?.textContent
  await waitFor(() => expect(detailText()).toContain('Meeting'))
  fireEvent.click(view.getByRole('button', { name: /First row/ }))
  await waitFor(() => expect(detailText()).toContain('First row'))
  expect(currentRoute.value.entityId).toBe('plan')
  expect(currentRoute.value.query.instance).toBe('first')
  act(() => { navigate(link) })
  await waitFor(() => expect(detailText()).toContain('Meeting'))
  expect(routeAddress(currentRoute.value)).toBe(link)
  expect(pageCallsFor(false, 'keeper:desk')).toHaveLength(1)
})

it.each(['/work/schedules/agenda', '/work/schedules?instance=expired'])('rejects incomplete schedule identity %s', async path => {
  const view = open(path)
  expect(view.getByRole('alert')).toBeTruthy()
  expect(calls).toHaveLength(0)
  expect(view.container.querySelector('.wk-schedule-actions')).toBeNull()
})

it('checks the target again on submit if the open dialog outlives a schedule invalidation', async () => {
  const view = open()
  fireEvent.click(await view.findByRole('button', { name: '수정' }))
  const dialog = await view.findByRole('dialog')
  act(() => { resourceCache.invalidateTopic('schedules') })
  fireEvent.submit(dialog.querySelector('form')!)
  await waitFor(() => expect(dialog.textContent).toContain('예약 정보가 변경됐거나'))
  expect(writes).toEqual([])
})

it('retains the selected instance and draft on a reply with only replacement ids', async () => {
  const view = open()
  fireEvent.click(await view.findByRole('button', { name: '수정' }))
  const dialog = await view.findByRole('dialog')
  const title = dialog.querySelector<HTMLInputElement>('[name="title"]')!
  fireEvent.change(title, { target: { value: 'Do not lose this' } })
  write = () => Response.json({ ok: true, data: { schedule_id: linked.schedule_id, schedule_instance_id: 'edited' } })
  fireEvent.submit(dialog.querySelector('form')!)
  await waitFor(() => expect(dialog.querySelector('[role="alert"]')).not.toBeNull())
  expect(writes).toHaveLength(1)
  expect(currentRoute.value.query.instance).toBe('expected')
  expect(title.value).toBe('Do not lose this')
})

it('follows the replacement instance returned by edit even outside the loaded page', async () => {
  const view = open()
  const edit = await view.findByRole('button', { name: '수정' })
  edit.focus()
  fireEvent.click(edit)
  const dialog = await view.findByRole('dialog')
  fireEvent.change(dialog.querySelector('[name="title"]')!, { target: { value: 'Updated meeting' } })
  const saved = row(linked.schedule_id, 'edited', 'Updated meeting')
  write = () => Response.json({ ok: true, data: { ...saved, edited_at: due - 500 } })
  readDetail = () => detail(saved)
  fireEvent.submit(dialog.querySelector('form')!)
  await waitFor(() => expect(view.container.querySelector('.md-detail')?.textContent).toContain('Updated meeting'))
  expect(writes).toMatchObject([{ schedule_id: 'agenda', expected_schedule_instance_id: 'expected' }])
  expect(currentRoute.value.query.instance).toBe('edited')
  expect(view.getByRole('region', { name: '예약 상세' }).contains(document.activeElement)).toBe(true)
  expect(detailCallsFor(first.schedule_id)).toHaveLength(0)
})

it.each([
  { keeper: 'desk', status: 409 },
  { keeper: null, status: 409 },
  { keeper: 'desk', status: 200 },
])('retains the current selection and focus after a late $status with Keeper scope $keeper', async ({ keeper, status }) => {
  const success = write
  let finish!: (response: Response) => void
  write = () => new Promise(resolve => { finish = resolve })
  const view = open()
  fireEvent.click(await view.findByRole('button', { name: '수정' }))
  const dialog = await view.findByRole('dialog')
  fireEvent.submit(dialog.querySelector('form')!)
  await waitFor(() => expect(writes).toHaveLength(1))

  const other = scheduleHistoryRoute(keeper, { scheduleId: first.schedule_id, scheduleInstanceId: first.schedule_instance_id })
  act(() => { navigate(other) })
  await waitFor(() => expect(view.container.querySelector('.md-detail')?.textContent).toContain('First row'))
  await view.findByRole('button', { name: '수정' })
  const filter = view.getByRole('combobox', { name: '예약 대상 Keeper' })
  filter.focus()
  await act(async () => finish(status === 200 ? await success() : Response.json({ error: 'late failure' }, { status })))
  await waitFor(() => expect(detailCallsFor(first.schedule_id)).toHaveLength(2))
  expect(detailCallsFor(linked.schedule_id)).toHaveLength(1)
  expect((view.getByRole('button', { name: '수정' }) as HTMLButtonElement).disabled).toBe(false)
  expect(routeAddress(currentRoute.value)).toBe(other)
  expect(document.activeElement).toBe(filter)
  expect(view.queryByRole('dialog')).toBeNull()
})

it('distinguishes an empty trailing page from an empty ledger and returns to the first page', async () => {
  const view = open(scheduleHistoryRoute('desk'))
  fireEvent.click(await view.findByRole('button', { name: '다음 페이지' }))
  await view.findByText(/이 페이지에 표시할 예약이 없습니다/)
  expect(view.container.querySelector('.wk-schedule-detail')).toBeNull()
  fireEvent.click(view.getByRole('button', { name: '이전 페이지' }))
  await waitFor(() => expect(view.container.querySelector('.md-detail')?.textContent).toContain('First row'))
})

it('keeps the schedule detail active when the Escape that dismissed its dialog repeats', async () => {
  const view = open()
  const edit = await view.findByRole('button', { name: '수정' })
  fireEvent.click(edit)
  const dialog = await view.findByRole('dialog')
  fireEvent.keyDown(dialog, { key: 'Escape' })
  await waitFor(() => expect(document.activeElement).toBe(edit))

  fireEvent.keyDown(edit, { key: 'Escape', repeat: true })
  expect(document.activeElement).toBe(edit)
  fireEvent.keyUp(edit, { key: 'Escape' })
  fireEvent.keyDown(edit, { key: 'Escape' })
  expect(view.getByRole('region', { name: '예약 목록' }).contains(document.activeElement)).toBe(true)
  expect(writes).toEqual([])
})
