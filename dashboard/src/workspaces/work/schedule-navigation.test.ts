// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { h } from '../../lib/html'
import { currentRoute, navigate, resetRouterForTests, resolveRoute, routeAddress } from '../../routes/router'
import { scheduleHistoryRoute } from '../../routes/work-tasks-view'
import { makeSignedInSession } from '../../test-support/auth-session'
import { SchedulesTab } from './schedules-tab'
import { scheduleDetailPath, schedulePagePath } from './schedule-observation'

const row = (id: string, instance: string, title: string) => ({
  schedule_id: id, schedule_instance_id: instance, status: 'scheduled', payload_summary: title,
  payload_keeper_name: 'desk', payload_target: 'keeper:desk',
  payload: { kind: 'masc.keeper_wake', body: { keeper_name: 'desk', message: 'Review the ledger.', title } },
})
const first = row('plan', 'first', 'First row')
const linked = row('agenda', 'expected', 'Meeting')
const link = scheduleHistoryRoute('desk', { scheduleId: linked.schedule_id, scheduleInstanceId: linked.schedule_instance_id })
const endpoint = schedulePagePath(false, 'desk')
function detail(request: typeof first) {
  return Response.json({ status: 'found', schedule_id: request.schedule_id, request, wakes: [] })
}

let readDetail: () => Response | Promise<Response>
let write: () => Response | Promise<Response>
let page: Record<string, unknown>
let calls: string[]
let writes: Record<string, unknown>[]

function open(path = link) {
  resetRouterForTests(path)
  const route = resolveRoute(path)
  return render(h(SchedulesTab, { subroute: route.subroute, entityId: route.entityId, onNavigate: navigate, onInspect: vi.fn() }))
}

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession({ role: 'admin' })
  resourceCache.clearAll()
  readDetail = () => detail(linked)
  write = () => Response.json({ ok: true, data: { schedule_id: linked.schedule_id, schedule_instance_id: 'edited' } })
  page = { status: 'ok', requests: [first], request_count: 2, next_cursor: 'more', truncated: true }
  calls = []
  writes = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = String(input)
    calls.push(path)
    if (path === endpoint || path === schedulePagePath(false, '')) return Response.json(page)
    if (path === schedulePagePath(false, 'desk', 'more')) {
      return Response.json({ status: 'ok', request_count: 1, requests: [] })
    }
    if (path === scheduleDetailPath(first.schedule_id)) return detail(first)
    if (path === scheduleDetailPath(linked.schedule_id)) return readDetail()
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

it('reads the linked instance outside the first page, retaining it read-only until a refresh settles', async () => {
  const view = open()
  const edit = await view.findByRole('button', { name: '수정' }) as HTMLButtonElement
  expect(calls).toContain(scheduleDetailPath(linked.schedule_id))
  expect(calls).not.toContain(scheduleDetailPath(first.schedule_id))
  expect(calls.some(path => path.includes('/dashboard/execution') || path.startsWith('/graphql'))).toBe(false)
  let finish!: (reply: Response) => void
  readDetail = () => new Promise(resolve => { finish = resolve })
  fireEvent.click(view.getByRole('button', { name: '새로고침' }))
  await waitFor(() => expect(edit.disabled).toBe(true))
  expect(view.container.querySelector('.md-detail')?.textContent).toContain('Meeting')
  await act(async () => finish(detail(linked)))
  await waitFor(() => expect(edit.disabled).toBe(false))
  expect(edit.isConnected).toBe(true)
})

it('never substitutes another instance or offers to act on it when a link has expired', async () => {
  const replacement = row(linked.schedule_id, 'new-id', 'Replacement')
  page = { status: 'ok', requests: [first, replacement] }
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
  page = { status: 'ok', requests: [first, linked] }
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
  expect(calls.filter(path => path === endpoint)).toHaveLength(1)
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

it('follows the replacement instance returned by edit even outside the loaded page', async () => {
  const view = open()
  const edit = await view.findByRole('button', { name: '수정' })
  edit.focus()
  fireEvent.click(edit)
  const dialog = await view.findByRole('dialog')
  readDetail = () => detail(row(linked.schedule_id, 'edited', 'Updated meeting'))
  fireEvent.submit(dialog.querySelector('form')!)
  await waitFor(() => expect(view.container.querySelector('.md-detail')?.textContent).toContain('Updated meeting'))
  expect(writes).toMatchObject([{ schedule_id: 'agenda', expected_schedule_instance_id: 'expected' }])
  expect(currentRoute.value.query.instance).toBe('edited')
  expect(view.getByRole('region', { name: '예약 상세' }).contains(document.activeElement)).toBe(true)
  expect(calls).not.toContain(scheduleDetailPath(first.schedule_id))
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
  await waitFor(() => expect(calls.filter(path => path === scheduleDetailPath(first.schedule_id))).toHaveLength(2))
  expect(calls.filter(path => path === scheduleDetailPath(linked.schedule_id))).toHaveLength(1)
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
