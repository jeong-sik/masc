// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { observerHeaders } from '../../../fixtures/observer/headers'
import { observerConnected, resetObserverStateForTests, startObserverStream, stopObserverStream } from '../../core/observer'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationPageData,
  gqlScheduledAutomationUnavailableData,
} from '../../test-support/gate-graphql'
import {
  AddonSchedulesCard,
  buildLaneScheduleCancelBody,
  buildLaneScheduleCreateBody,
  buildLaneScheduleUpdateBody,
  parseLaneActionJson,
  SCHEDULE_CANCEL_TOOL_PATH,
  SCHEDULE_CREATE_TOOL_PATH,
  SCHEDULE_UPDATE_TOOL_PATH,
} from './addon-schedules-card'
import { scheduleGet } from '../../test-support/schedule-get'
import { cancelledLane, storedLane, studyReceipt } from '../../test-support/lane-schedule'
import { starterPlan } from './study-plan'
import { newWhenEdit, storedWhenEdit } from '../work/schedule-when'

function jsonRes(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function wireScheduleRow(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    schedule_id: 'sched-1',
    schedule_instance_id: 'inst-1',
    status: 'scheduled',
    next_due_at_iso: '2026-12-08T00:00:00Z',
    next_due_at: 1_796_688_000,
    recurrence_kind: 'interval',
    recurrence_summary: '매 3600초',
    recurrence: { kind: 'interval', interval_sec: 3600 },
    payload: {
      kind: 'masc.lane_act',
      body: { installation_id: 'quiz', action: { kind: 'compose', questions: 3 } },
    },
    payload_target: 'lane:quiz',
    payload_summary: '{"kind":"compose","questions":3}',
    last_wake: {
      attempt_id: 'att-1',
      status: 'succeeded',
      due_at_iso: '2026-12-07T23:00:00Z',
      finished_at_iso: '2026-12-07T23:00:01Z',
    },
    dispatch_receipt: { kind: 'masc.lane_act.handed_over' },
    ...overrides,
  }
}

const studySchedule = { zone: 'Asia/Seoul', operatorOnly: true, plan: starterPlan }

function openDetails(container: HTMLElement) {
  const details = container.querySelector<HTMLDetailsElement>('[data-testid="addon-schedules-card"]')!
  details.open = true
  fireEvent(details, new Event('toggle'))
}

describe('lane schedule path & payload helpers', () => {
  it('parses only JSON objects as Lane actions', () => {
    expect(parseLaneActionJson('{"kind":"ping"}')).toEqual({ ok: true, value: { kind: 'ping' } })
    expect(parseLaneActionJson('[1,2]').ok).toBe(false)
    expect(parseLaneActionJson('null').ok).toBe(false)
    expect(parseLaneActionJson('"text"').ok).toBe(false)
    expect(parseLaneActionJson('{bad').ok).toBe(false)
    const badSyntax = parseLaneActionJson('{bad')
    expect(badSyntax.ok ? '' : badSyntax.error).toBe('action JSON 형식을 확인하세요.')
    const nonObj = parseLaneActionJson('[1,2]')
    expect(nonObj.ok ? '' : nonObj.error).toBe('action은 JSON 객체({ ... })여야 합니다.')
  })

  it('builds create, update and cancel bodies, and leaves the stored time out of an update that did not change it', () => {
    const now = Date.parse('2026-12-08T00:00:00Z')
    const actionText = '{"kind":"compose","questions":5}'
    const time = newWhenEdit(now)
    const due = Date.parse('2026-12-08T01:30:00Z')
    const chosen = { ...time, draft: { ...time.draft, once: { kind: 'once', at: due } as const } }
    expect(buildLaneScheduleCreateBody('quiz', ' custom-id ', actionText, chosen, now)).toEqual({
      ok: true,
      value: {
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 5 },
        recurrence_kind: 'one_shot',
        due_at_iso: '2026-12-08T01:30:00.000Z',
        schedule_id: 'custom-id',
      },
    })
    expect(buildLaneScheduleCreateBody('quiz', '', '{broken', chosen, now).ok).toBe(false)

    const row = { scheduleId: 'sched-1', scheduleInstanceId: 'inst-1' }
    const kept = storedWhenEdit({
      repeat: { kind: 'one_shot' }, nextDueAt: '2026-12-08T00:30:00Z', dueAt: null, expiresAt: null, expiresAtUnix: 1_800_000_000,
    }, now)!
    const saved = {
      schedule_id: 'sched-1',
      expected_schedule_instance_id: 'inst-1',
      installation_id: 'quiz',
      action: { kind: 'compose', questions: 5 },
    }
    expect(buildLaneScheduleUpdateBody(row, 'quiz', actionText, kept, now)).toEqual({ ok: true, value: saved })
    expect(buildLaneScheduleUpdateBody(row, 'quiz', actionText, null, now)).toEqual({ ok: true, value: saved })
    expect(buildLaneScheduleUpdateBody(row, 'quiz', actionText, { ...kept, draft: chosen.draft }, now)).toEqual({
      ok: true,
      value: { ...saved, recurrence_kind: 'one_shot', due_at_iso: '2026-12-08T01:30:00.000Z', expires_at_unix: 1_800_000_000 },
    })

    expect(buildLaneScheduleCancelBody(row, '   ').ok).toBe(false)
    const unidentified = { scheduleId: 'sched-2', scheduleInstanceId: null }
    expect(buildLaneScheduleCancelBody(unidentified, 'done').ok).toBe(false)
    expect(buildLaneScheduleUpdateBody(unidentified, 'quiz', actionText, kept, now).ok).toBe(false)
    expect(parseLaneActionJson('{"kind":"ping","kind":"replace"}').ok).toBe(false)
  })
})

describe('AddonSchedulesCard', () => {
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  it('performs zero fetch calls while collapsed, fetches lazily on open, and renders empty/unavailable states', async () => {
    const pageReads: Record<string, unknown>[] = []
    let mode: 'empty' | 'unavailable' = 'empty'
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'ScheduledAutomationPageQuery') {
        pageReads.push(gql.vars)
        if (mode === 'unavailable') {
          return jsonRes({ data: gqlScheduledAutomationUnavailableData('store offline') })
        }
        return jsonRes({ data: gqlScheduledAutomationPageData([], { activeOnlySelector: false, payloadTargetSelector: 'lane:quiz' }) })
      }
      return jsonRes({})
    }) as typeof fetch

    const { container } = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${true} />`)
    expect(pageReads).toEqual([])
    expect(container.querySelector('[data-testid="addon-schedule-new-btn"]')).toBeNull()

    await act(async () => { openDetails(container) })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-schedules-empty"]')).not.toBeNull())
    expect(container.querySelector('[data-testid="addon-schedules-empty"]')?.textContent).toBe('이 모듈에 등록된 예약이 없습니다.')
    expect(pageReads).toEqual([{ activeOnly: false, payloadTarget: 'lane:quiz', cursor: null }])

    // Closing and re-opening after a successful read does not refetch redundantly.
    const details = container.querySelector<HTMLDetailsElement>('[data-testid="addon-schedules-card"]')!
    details.open = false
    fireEvent(details, new Event('toggle'))
    details.open = true
    fireEvent(details, new Event('toggle'))
    expect(pageReads).toHaveLength(1)

    // Manual refresh reloads and displays unavailable reason.
    mode = 'unavailable'
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-refresh-btn"]')!)
    })
    await vi.waitFor(() => expect(container.querySelector('[data-testid="addon-schedules-unavailable"]')?.textContent).toContain('store offline'))
    expect(pageReads).toHaveLength(2)
  })

  it('keeps the due time visible on an ordinary lane when no next run has been scheduled', async () => {
    const due = '2026-12-08T01:30:00Z'
    const row = wireScheduleRow({ status: 'due', due_at_iso: due, next_due_at_iso: null, next_due_at: null })
    globalThis.fetch = vi.fn(async () => jsonRes({
      data: gqlScheduledAutomationPageData([gqlScheduleRequestFromRest(row)], {
        activeOnlySelector: false, payloadTargetSelector: 'lane:quiz',
      }),
    }))
    const view = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin />`)
    await act(async () => { openDetails(view.container) })
    const item = within(await view.findByTestId('addon-schedule-row'))
    const time = item.getByText(/^현재 회차 예정 시각/).querySelector('time')
    expect(Date.parse(time?.dateTime ?? '')).toBe(Date.parse(due))
    expect(item.queryByText(/^다음 예정/)).toBeNull()
  })

  it('reads the existing study schedule, preserves its target and saves separate review and reading rules', async () => {
    const calls: { url: string; body: unknown }[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        const body = JSON.parse(String(init.body))
        calls.push({ url, body })
        const data = url === SCHEDULE_UPDATE_TOOL_PATH
          ? storedLane(body, 'replacement', 'operator', Date.parse('2026-12-07T23:59:00Z'),
              Date.parse('2026-12-08T00:00:00Z'), { kind: 'interval', interval_sec: 3600 })
          : studyReceipt(body)
        return jsonRes({ ok: true, data })
      }
      return jsonRes({ data: gqlScheduledAutomationPageData([gqlScheduleRequestFromRest(wireScheduleRow())],
        { activeOnlySelector: false, payloadTargetSelector: 'lane:quiz' }) })
    }) as typeof fetch

    const chosen = { ...studySchedule, plan: { ...starterPlan, questions: '8', mode: 'quick' } as const }
    const view = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${true} studySchedule=${chosen} />`)
    const saved = within(await view.findByRole('group', { name: '저장된 예약' }))
    const proposal = within(view.getByRole('group', { name: '새 예약' }))
    expect(proposal.getByRole('button', { name: '출제 예약하기' })).toBeTruthy()
    fireEvent.click(saved.getByLabelText('sched-1 수정'))
    expect(calls).toEqual([])
    expect(view.queryByTestId('addon-schedule-action-input')).toBeNull()
    const editing = within(view.getByRole('group', { name: '예약할 문제' }))
    expect(editing.getByRole('button', { name: '섞어 풀기', pressed: true })).toBeTruthy()
    expect(editing.getByLabelText<HTMLInputElement>('문제 수').value).toBe('3')
    fireEvent.input(editing.getByLabelText('처음 읽을 기간 (시간)'), { target: { value: '12' } })
    fireEvent.click(view.getByTestId('addon-schedule-new-btn'))
    fireEvent.click(view.getByLabelText('sched-1 취소'))
    expect(view.queryByTestId('addon-schedule-cancel-form')).toBeNull()
    expect(within(view.container).getByLabelText<HTMLInputElement>('처음 읽을 기간 (시간)').value).toBe('12')
    fireEvent.click(view.getByRole('button', { name: '오답 다시 풀기' }))
    expect(view.queryByLabelText('처음 읽을 기간 (시간)')).toBeNull()
    await act(async () => fireEvent.click(view.getByTestId('addon-schedule-submit-btn')))
    expect(calls).toEqual([{ url: SCHEDULE_UPDATE_TOOL_PATH, body: {
      installation_id: 'quiz', schedule_id: 'sched-1', expected_schedule_instance_id: 'inst-1',
      action: { kind: 'compose', mode: 'review', questions: 3 },
    } }])

    fireEvent.click(view.getByTestId('addon-schedule-new-btn'))
    const fresh = within(view.getByRole('group', { name: '예약할 문제' }))
    expect(fresh.getByRole('button', { name: '한 가지 고르기', pressed: true })).toBeTruthy()
    expect(fresh.getByLabelText<HTMLInputElement>('문제 수').value).toBe('8')
    fireEvent.input(view.getByLabelText('문제 수'), { target: { value: '4' } })
    fireEvent.input(view.getByLabelText('처음 읽을 기간 (시간)'), { target: { value: '72' } })
    await act(async () => fireEvent.click(view.getByTestId('addon-schedule-submit-btn')))
    expect(calls[1]).toMatchObject({ url: SCHEDULE_CREATE_TOOL_PATH, body: {
      installation_id: 'quiz', action: { kind: 'compose', questions: 4, mode: 'quick', initial_window_hours: 72 },
      recurrence_kind: 'cron', recurrence_timezone: 'Asia/Seoul',
    } })
  })

  it('keeps the proposed schedule and custom ID when switching to the JSON editor', async () => {
    const settings = { ...studySchedule, plan: { mode: 'quick', questions: '2', windowHours: '12' } } as const
    const calls: unknown[] = []
    globalThis.fetch = async (input, init) => {
      if (parseGraphqlRequest(input, init)?.op === 'ScheduledAutomationPageQuery') {
        return jsonRes({ data: gqlScheduledAutomationPageData([], { activeOnlySelector: false, payloadTargetSelector: 'lane:quiz' }) })
      }
      const body = JSON.parse(String(init?.body))
      calls.push({ url: String(input), body })
      return jsonRes({ ok: true, data: studyReceipt(body) }, 201)
    }
    const view = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin studySchedule=${settings} />`)
    await view.findByTestId('addon-schedules-empty')
    fireEvent.click(view.getByRole('button', { name: '출제 예약하기' }))
    fireEvent.click(view.getByText('고급 설정'))
    fireEvent.input(view.getByLabelText('예약 id'), { target: { value: 'lunch' } })
    fireEvent.click(view.getByRole('button', { name: '다른 작업을 JSON으로 예약' }))
    const action = { kind: 'compose', mode: 'quick', questions: 2, initial_window_hours: 12 }
    const raw = within(view.container).getByLabelText<HTMLTextAreaElement>('예약 action JSON')
    expect(JSON.parse(raw.value)).toEqual(action)
    expect(calls).toEqual([])
    await act(async () => fireEvent.click(view.getByRole('button', { name: '예약 등록' })))
    expect(calls).toEqual([{ url: SCHEDULE_CREATE_TOOL_PATH, body: expect.objectContaining({
      installation_id: 'quiz', schedule_id: 'lunch', action,
    }) }])
  })

  it('follows a cancellation in another tab without replacing the study settings being edited', async () => {
    let changes!: ReadableStreamDefaultController<Uint8Array>
    const stream = new ReadableStream<Uint8Array>({ start(controller) { changes = controller } })
    resetObserverStateForTests()
    const observer = startObserverStream({ autoReconnect: false, fetchImpl: async () => new Response(stream, { headers: observerHeaders }) })
    let active = true
    const writes: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (parseGraphqlRequest(input, init)?.op !== 'ScheduledAutomationPageQuery') {
        writes.push(String(input))
        return jsonRes({}, 400)
      }
      const row = wireScheduleRow({ status: active ? 'scheduled' : 'cancelled' })
      return jsonRes({ data: gqlScheduledAutomationPageData([gqlScheduleRequestFromRest(row)],
        { activeOnlySelector: false, payloadTargetSelector: 'lane:quiz' }) })
    }) as typeof fetch
    try {
      await vi.waitFor(() => expect(observerConnected.value).toBe(true))
      const view = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${true} studySchedule=${studySchedule} />`)
      fireEvent.click(await view.findByLabelText('sched-1 수정'))
      const form = within(view.container)
      const count = form.getByLabelText<HTMLInputElement>('문제 수')
      fireEvent.input(count, { target: { value: '6' } })
      active = false
      const notice = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation',
        topic: 'scheduled_automation', scope: 'workspace', ts_unix: 1235 }
      changes.enqueue(new TextEncoder().encode(`data: ${JSON.stringify(notice)}\n\n`))
      await view.findByText(/예약이 바뀌었습니다/)
      expect(view.queryByLabelText('sched-1 수정')).toBeNull()
      expect(form.getByLabelText<HTMLInputElement>('문제 수').value).toBe('6')
      expect(form.getByRole<HTMLButtonElement>('button', { name: '변경 저장' }).disabled).toBe(true)
      fireEvent.submit(view.getByTestId('addon-schedule-form'))
      expect(writes).toEqual([])
    } finally {
      changes.close()
      await observer
      stopObserverStream()
      resetObserverStateForTests()
    }
  })

  it('copies an automated study request to a new operator schedule only after confirmation', async () => {
    const calls: { url: string; body: unknown }[] = []
    const prior = wireScheduleRow({ requested_by: { kind: 'automated_actor', id: 'planner' } })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (parseGraphqlRequest(input, init)?.op === 'ScheduledAutomationPageQuery') {
        return jsonRes({ data: gqlScheduledAutomationPageData([gqlScheduleRequestFromRest(prior)],
          { activeOnlySelector: false, payloadTargetSelector: 'lane:quiz' }) })
      }
      const body = JSON.parse(String(init?.body))
      calls.push({ url: String(input), body })
      const due = Date.parse(body.due_at_iso)
      return jsonRes({ ok: true, data: storedLane(body, 'copy', makeSignedInSession().accountId, due - 60000, due,
        { kind: 'interval', interval_sec: 3600 }) }, 201)
    }) as typeof fetch
    const onChanged = vi.fn()
    const view = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${true}
      studySchedule=${studySchedule} onChanged=${onChanged} />`)
    const copy = await view.findByLabelText('sched-1 설정으로 새 예약')
    expect(view.getByText('실행 계정 확인')).toBeTruthy()
    expect(view.queryByLabelText('sched-1 수정')).toBeNull()
    expect(view.getByLabelText('sched-1 취소')).toBeTruthy()
    const history = within(view.container).getByRole<HTMLAnchorElement>('link', { name: '기존 예약 확인' })
    expect(new URLSearchParams(history.hash.split('?')[1]).get('instance')).toBe('inst-1')
    fireEvent.click(copy)
    fireEvent.click(view.getByText('고급 설정'))
    const id = within(view.container).getByLabelText<HTMLInputElement>('예약 id')
    expect(id.value).toBe('')
    fireEvent.input(id, { target: { value: 'sched-1' } })
    fireEvent.click(copy)
    expect(id.value).toBe('sched-1')
    const submit = view.getByTestId('addon-schedule-submit-btn')
    await act(async () => fireEvent.click(submit))
    expect(calls).toEqual([])
    expect(onChanged).not.toHaveBeenCalled()
    fireEvent.input(id, { target: { value: '' } })
    await act(async () => fireEvent.click(submit))
    expect(onChanged).toHaveBeenCalledOnce()
    expect(calls).toEqual([{ url: SCHEDULE_CREATE_TOOL_PATH, body: {
      schedule_id: expect.any(String), installation_id: 'quiz', action: { kind: 'compose', questions: 3, mode: 'mixed' },
      recurrence_kind: 'interval', recurrence_interval_sec: 3600, due_at_iso: expect.any(String),
    } }])
  })

  it('keeps an automated request editable on a shared installation', async () => {
    const prior = wireScheduleRow({ requested_by: { kind: 'automated_actor', id: 'planner' } })
    const shared = { ...studySchedule, operatorOnly: false }
    globalThis.fetch = vi.fn(async () => jsonRes({ data: gqlScheduledAutomationPageData([gqlScheduleRequestFromRest(prior)],
      { activeOnlySelector: false, payloadTargetSelector: 'lane:quiz' }) })) as typeof fetch
    const view = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${true} studySchedule=${shared} />`)
    fireEvent.click(await view.findByLabelText('sched-1 수정'))
    expect(view.getByTestId('addon-schedule-form')).toBeTruthy()
    expect(view.queryByLabelText('sched-1 설정으로 새 예약')).toBeNull()
    expect(view.queryByText('실행 계정 확인')).toBeNull()
  })

  it('supports admin create, update, cancel, and preserves drafts on invalid input or server refusal', async () => {
    let rows: Record<string, unknown>[] = [
      wireScheduleRow(),
      wireScheduleRow({ schedule_id: 'sched-run', schedule_instance_id: 'inst-run', status: 'running' }),
      wireScheduleRow({ schedule_id: 'sched-done', schedule_instance_id: 'inst-done', status: 'succeeded' }),
    ]
    const calls: { readonly url: string; readonly body: Record<string, unknown> }[] = []
    const lookups: string[] = []

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        const body = JSON.parse(String(init.body ?? '{}')) as Record<string, unknown>
        if (url.endsWith('/mcp')) return scheduleGet(body, id => {
          lookups.push(id)
          if (lookups.length === 1) return { schedule_id: id }
          const original = calls[0]!.body
          const due = Date.parse(original.recurrence_start_date + 'T08:30:00Z')
          const saved = storedLane(original, 'inst-new', makeSignedInSession().accountId, due - 604800000, due,
            { kind: 'cron', expression: '30 10 1 * *', timezone: 'Europe/Paris' })
          rows = [...rows, saved]
          return saved
        })
        calls.push({ url, body })
        if (url === SCHEDULE_CREATE_TOOL_PATH) {
          return jsonRes({ ok: false, error: 'receipt publication failed' }, 400)
        }
        if (url === SCHEDULE_UPDATE_TOOL_PATH) {
          const saved = storedLane(body, 'inst-1-v2', 'operator', Date.parse('2026-12-07T23:59:00Z'),
            Date.parse('2026-12-08T00:00:00Z'), { kind: 'interval', interval_sec: 3600 })
          rows = rows.map(r => r.schedule_id === body.schedule_id ? saved : r)
          return jsonRes({ ok: true, data: saved })
        }
        if (url === SCHEDULE_CANCEL_TOOL_PATH) {
          const result = cancelledLane(body, 'operator', Date.parse('2026-12-07T23:59:59Z'))
          rows = rows.map(r => r.schedule_id === body.schedule_id
            ? { ...r, ...result.schedule, next_due_at_iso: null } : r)
          return jsonRes({ ok: true, data: result })
        }
      }
      return jsonRes({
        data: gqlScheduledAutomationPageData(rows.map(gqlScheduleRequestFromRest), {
          activeOnlySelector: false,
          payloadTargetSelector: 'lane:quiz',
        }),
      })
    }) as typeof fetch

    const onChanged = vi.fn()
    const { container, getByRole } = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${true} onChanged=${onChanged} />`)
    await act(async () => { openDetails(container) })
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="addon-schedule-row"]')).toHaveLength(3))

    // Running row has no 수정 button and disabled 취소 button; succeeded row has neither.
    expect(container.querySelector('button[aria-label="sched-run 수정"]')).toBeNull()
    expect(container.querySelector<HTMLButtonElement>('button[aria-label="sched-run 취소"]')?.disabled).toBe(true)
    expect(container.querySelector('button[aria-label="sched-done 수정"]')).toBeNull()
    expect(container.querySelector('button[aria-label="sched-done 취소"]')).toBeNull()

    // 1. Create: invalid JSON preserves draft and sends nothing.
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-new-btn"]')!)
    const actionInput = () => container.querySelector<HTMLTextAreaElement>('[data-testid="addon-schedule-action-input"]')!
    fireEvent.input(actionInput(), { target: { value: '{broken' } })
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')?.textContent).toContain('JSON')
    expect(actionInput().value).toBe('{broken')
    expect(calls).toHaveLength(0)

    // A rule with nothing in it preserves draft and sends nothing.
    fireEvent.input(actionInput(), { target: { value: '{"kind":"compose","questions":7}' } })
    fireEvent.click(getByRole('radio', { name: 'cron' }))
    const rule = getByRole('textbox', { name: 'cron 규칙' })
    fireEvent.change(rule, { target: { value: '' } })
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')?.textContent).toContain('cron')
    expect(actionInput().value).toBe('{"kind":"compose","questions":7}')
    expect(calls).toHaveLength(0)

    // The route can return a runtime failure after the write. Keep the draft and message.
    fireEvent.change(rule, { target: { value: '30 10 1 * *' } })
    fireEvent.change(getByRole('combobox', { name: '시간대' }), { target: { value: 'Europe/Paris' } })
    fireEvent.click(getByRole('button', { name: '시작 날짜' }))
    const start = container.querySelector<HTMLInputElement>('input[aria-label="시작 날짜"]')!
    const startDate = `${new Date().getUTCFullYear() + 1}-06-01`
    fireEvent.change(start, { target: { value: startDate } })
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    })
    expect(calls).toHaveLength(1)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')?.textContent).toContain('receipt publication failed')
    expect(onChanged).not.toHaveBeenCalled()
    expect(actionInput().value).toBe('{"kind":"compose","questions":7}')

    // A matching public ID is insufficient evidence of a committed occurrence.
    expect(getByRole('button', { name: '등록 결과 확인' })).toBeDefined()
    expect(actionInput().disabled).toBe(true)
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    })
    expect(lookups).toEqual([calls[0]!.body.schedule_id])
    expect(calls).toHaveLength(1)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')).toBeTruthy()
    expect(onChanged).not.toHaveBeenCalled()
    expect(actionInput().value).toBe('{"kind":"compose","questions":7}')

    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    })
    expect(calls[0]!.body.schedule_id).toEqual(expect.any(String))
    expect(calls).toHaveLength(1)
    expect(lookups).toEqual([calls[0]!.body.schedule_id, calls[0]!.body.schedule_id])
    expect(calls[0]).toEqual({
      url: SCHEDULE_CREATE_TOOL_PATH,
      body: {
        schedule_id: calls[0]!.body.schedule_id,
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 7 },
        recurrence_kind: 'cron',
        recurrence_cron: '30 10 1 * *',
        recurrence_timezone: 'Europe/Paris',
        recurrence_start_date: startDate,
      },
    })
    expect(container.querySelector('[data-testid="addon-schedule-form"]')).toBeNull()
    expect(shellToasts.value.some((t) => t.tone === 'info' && t.message.includes('새로 등록하지 않았습니다'))).toBe(true)
    expect(onChanged).toHaveBeenCalledTimes(1)
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="addon-schedule-row"]')).toHaveLength(4))

    // 2. Edit active lane schedule (content-only default omits due/recurrence and includes CAS instance id).
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="sched-1 수정"]')!)
    fireEvent.input(actionInput(), { target: { value: '{"kind":"compose","questions":10}' } })
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    })
    expect(calls[1]).toEqual({
      url: SCHEDULE_UPDATE_TOOL_PATH,
      body: {
        schedule_id: 'sched-1',
        expected_schedule_instance_id: 'inst-1',
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 10 },
      },
    })
    await vi.waitFor(() => expect(container.textContent).toContain('"questions":10'))
    expect(onChanged).toHaveBeenCalledTimes(2)

    // 3. Cancel active schedule: blank reason blocked, valid reason posts expected_schedule_instance_id + reason.
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="sched-1 취소"]')!)
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-cancel-confirm-btn"]')!)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')?.textContent).toContain('취소 이유')
    expect(calls).toHaveLength(2)

    fireEvent.input(container.querySelector<HTMLInputElement>('[data-testid="addon-schedule-cancel-reason"]')!, {
      target: { value: 'operator pause' },
    })
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-cancel-confirm-btn"]')!)
    })
    expect(calls[2]).toEqual({
      url: SCHEDULE_CANCEL_TOOL_PATH,
      body: {
        schedule_id: 'sched-1',
        expected_schedule_instance_id: 'inst-1-v2',
        reason: 'operator pause',
      },
    })
    await vi.waitFor(() => expect(container.textContent).toContain('operator pause'))
    expect(onChanged).toHaveBeenCalledTimes(3)
  })

  it('hides create, edit, and cancel controls for non-admin sessions', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    globalThis.fetch = vi.fn(async () =>
      jsonRes({
        data: gqlScheduledAutomationPageData([gqlScheduleRequestFromRest(wireScheduleRow())], {
          activeOnlySelector: false,
          payloadTargetSelector: 'lane:quiz',
        }),
      }),
    ) as typeof fetch

    const { container } = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${false} />`)
    await act(async () => { openDetails(container) })
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="addon-schedule-row"]')).toHaveLength(1))
    expect(container.querySelector('[data-testid="addon-schedule-new-btn"]')).toBeNull()
    expect(container.querySelector('[data-testid="addon-schedule-edit-btn"]')).toBeNull()
    expect(container.querySelector('[data-testid="addon-schedule-cancel-btn"]')).toBeNull()
    expect(container.querySelector('[data-testid="addon-schedule-refresh-btn"]')).not.toBeNull()
  })
})
