// @vitest-environment jsdom

import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationPageData,
  gqlScheduledAutomationUnavailableData,
} from '../../test-support/gate-graphql'
import { laneSchedulePagePath } from '../work/schedule-observation'
import {
  AddonSchedulesCard,
  buildLaneScheduleCancelBody,
  buildLaneScheduleCreateBody,
  buildLaneScheduleTiming,
  buildLaneScheduleUpdateBody,
  parseLaneActionJson,
  SCHEDULE_CANCEL_TOOL_PATH,
  SCHEDULE_CREATE_TOOL_PATH,
  SCHEDULE_UPDATE_TOOL_PATH,
  type LaneScheduleFormDraft,
} from './addon-schedules-card'

function jsonRes(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

const baseDraft = (overrides: Partial<LaneScheduleFormDraft> = {}): LaneScheduleFormDraft => ({
  scheduleId: '',
  actionText: '{"kind":"compose","questions":5}',
  changeTiming: true,
  recurrenceKind: 'one_shot',
  dueMode: 'relative',
  dueInSec: '120',
  dueAtIso: '',
  intervalSec: '3600',
  dailyHour: '9',
  dailyMinute: '30',
  dailySecond: '0',
  cronExpr: '0 9 * * 1-5',
  timezone: 'Asia/Seoul',
  ...overrides,
})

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

function openDetails(container: HTMLElement) {
  const details = container.querySelector<HTMLDetailsElement>('[data-testid="addon-schedules-card"]')!
  details.open = true
  fireEvent(details, new Event('toggle'))
}

describe('lane schedule path & payload helpers', () => {
  it('builds encoded payload_target=lane:<installationId> URLs', () => {
    expect(laneSchedulePagePath('quiz')).toBe('/api/v1/dashboard/scheduled-automation?active_only=false&payload_target=lane%3Aquiz')
    expect(laneSchedulePagePath('my/lane', true, 'cur-1')).toBe(
      '/api/v1/dashboard/scheduled-automation?active_only=true&payload_target=lane%3Amy%2Flane&cursor=cur-1',
    )
  })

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

  it('builds one_shot, interval, daily, and cron timings enforcing one-of due rules and calendar validity', () => {
    expect(buildLaneScheduleTiming(baseDraft())).toEqual({
      ok: true,
      value: { recurrence_kind: 'one_shot', due_in_sec: 120 },
    })
    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'one_shot', dueMode: 'auto' })).ok).toBe(false)
    expect(buildLaneScheduleTiming(baseDraft({ dueInSec: '0' })).ok).toBe(false)
    expect(buildLaneScheduleTiming(baseDraft({ dueInSec: '1.5' })).ok).toBe(false)

    expect(buildLaneScheduleTiming(baseDraft({ dueMode: 'iso', dueAtIso: '2026-12-08T09:00:00+09:00' }))).toEqual({
      ok: true,
      value: { recurrence_kind: 'one_shot', due_at_iso: '2026-12-08T09:00:00+09:00' },
    })
    expect(buildLaneScheduleTiming(baseDraft({ dueMode: 'iso', dueAtIso: '2026-12-08T09:00:00' })).ok).toBe(false)
    expect(buildLaneScheduleTiming(baseDraft({ dueMode: 'iso', dueAtIso: '2026-02-31T09:00:00Z' })).ok).toBe(false)

    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'interval', intervalSec: '300' }))).toEqual({
      ok: true,
      value: { recurrence_kind: 'interval', due_in_sec: 120, recurrence_interval_sec: 300 },
    })
    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'interval', intervalSec: '0' })).ok).toBe(false)

    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'daily', dueMode: 'auto', dailySecond: '' }))).toEqual({
      ok: true,
      value: {
        recurrence_kind: 'daily',
        recurrence_hour: 9,
        recurrence_minute: 30,
        recurrence_second: 0,
        recurrence_timezone: 'Asia/Seoul',
      },
    })
    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'daily', dailyHour: '24' })).ok).toBe(false)

    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'cron', dueMode: 'auto' }))).toEqual({
      ok: true,
      value: {
        recurrence_kind: 'cron',
        recurrence_cron: '0 9 * * 1-5',
        recurrence_timezone: 'Asia/Seoul',
      },
    })
    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'cron', cronExpr: '   ' })).ok).toBe(false)
    expect(buildLaneScheduleTiming(baseDraft({ recurrenceKind: 'cron', timezone: '' })).ok).toBe(false)
  })

  it('builds create, update (preserving expiry on timing change), and cancel bodies', () => {
    expect(buildLaneScheduleCreateBody('quiz', baseDraft({ scheduleId: ' custom-id ' }))).toEqual({
      ok: true,
      value: {
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 5 },
        recurrence_kind: 'one_shot',
        due_in_sec: 120,
        schedule_id: 'custom-id',
      },
    })

    const row = { scheduleId: 'sched-1', scheduleInstanceId: 'inst-1', expiresAt: null, expiresAtUnix: 1_800_000_000 }
    // Content-only update omits timing fields so the server keeps stored due/recurrence/expiry.
    expect(buildLaneScheduleUpdateBody(row, 'quiz', baseDraft({ changeTiming: false }))).toEqual({
      ok: true,
      value: {
        schedule_id: 'sched-1',
        expected_schedule_instance_id: 'inst-1',
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 5 },
      },
    })
    // Timing update forwards stored expires_at_unix so it is not dropped.
    expect(buildLaneScheduleUpdateBody(row, 'quiz', baseDraft({ changeTiming: true }))).toEqual({
      ok: true,
      value: {
        schedule_id: 'sched-1',
        expected_schedule_instance_id: 'inst-1',
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 5 },
        recurrence_kind: 'one_shot',
        due_in_sec: 120,
        expires_at_unix: 1_800_000_000,
      },
    })

    expect(buildLaneScheduleCancelBody(row, '   ').ok).toBe(false)
    expect(buildLaneScheduleCancelBody({ scheduleId: 'sched-2', scheduleInstanceId: null }, ' done ')).toEqual({
      ok: true,
      value: { schedule_id: 'sched-2', reason: 'done' },
    })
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

  it('supports admin create, update, cancel, and preserves drafts on invalid input or server refusal', async () => {
    let rows: Record<string, unknown>[] = [
      wireScheduleRow(),
      wireScheduleRow({ schedule_id: 'sched-run', schedule_instance_id: 'inst-run', status: 'running' }),
      wireScheduleRow({ schedule_id: 'sched-done', schedule_instance_id: 'inst-done', status: 'succeeded' }),
    ]
    const calls: { readonly url: string; readonly body: Record<string, unknown> }[] = []
    let failCreate = true

    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (init?.method === 'POST') {
        const body = JSON.parse(String(init.body ?? '{}')) as Record<string, unknown>
        calls.push({ url, body })
        if (url === SCHEDULE_CREATE_TOOL_PATH) {
          if (failCreate) return jsonRes({ ok: false, error: 'due_already_past: in the past' }, 400)
          rows = [...rows, wireScheduleRow({ schedule_id: 'sched-new', schedule_instance_id: 'inst-new', payload: { kind: 'masc.lane_act', body: { installation_id: 'quiz', action: body.action } } })]
          return jsonRes({ ok: true, message: 'created', data: { schedule_id: 'sched-new' } }, 201)
        }
        if (url === SCHEDULE_UPDATE_TOOL_PATH) {
          rows = rows.map((r) => r.schedule_id === body.schedule_id
            ? { ...r, schedule_instance_id: 'inst-1-v2', payload: { kind: 'masc.lane_act', body: { installation_id: 'quiz', action: body.action } } }
            : r)
          return jsonRes({ ok: true, message: 'updated', data: { schedule_instance_id: 'inst-1-v2' } })
        }
        if (url === SCHEDULE_CANCEL_TOOL_PATH) {
          rows = rows.map((r) => r.schedule_id === body.schedule_id
            ? { ...r, status: 'cancelled', cancellation: { reason: body.reason } }
            : r)
          return jsonRes({ ok: true, message: 'cancelled', data: { schedule_id: body.schedule_id } })
        }
      }
      return jsonRes({
        data: gqlScheduledAutomationPageData(rows.map(gqlScheduleRequestFromRest), {
          activeOnlySelector: false,
          payloadTargetSelector: 'lane:quiz',
        }),
      })
    }) as typeof fetch

    const { container } = render(html`<${AddonSchedulesCard} installationId="quiz" canAdmin=${true} />`)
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

    // Invalid due_in_sec preserves draft and sends nothing.
    fireEvent.input(actionInput(), { target: { value: '{"kind":"compose","questions":7}' } })
    const dueInput = container.querySelector<HTMLInputElement>('input[aria-label="due_in_sec"]')!
    fireEvent.input(dueInput, { target: { value: '0' } })
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')?.textContent).toContain('due_in_sec')
    expect(actionInput().value).toBe('{"kind":"compose","questions":7}')
    expect(calls).toHaveLength(0)

    // Server refusal preserves draft and shows exact server message.
    fireEvent.input(dueInput, { target: { value: '90' } })
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    })
    expect(calls).toHaveLength(1)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')?.textContent).toContain('due_already_past')
    expect(actionInput().value).toBe('{"kind":"compose","questions":7}')

    // Retry succeeds -> closes form, toasts, reloads.
    failCreate = false
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    })
    expect(calls[1]).toEqual({
      url: SCHEDULE_CREATE_TOOL_PATH,
      body: {
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 7 },
        recurrence_kind: 'one_shot',
        due_in_sec: 90,
      },
    })
    expect(container.querySelector('[data-testid="addon-schedule-form"]')).toBeNull()
    expect(shellToasts.value.some((t) => t.message.includes('새 예약 등록됨'))).toBe(true)
    await vi.waitFor(() => expect(container.querySelectorAll('[data-testid="addon-schedule-row"]')).toHaveLength(4))

    // 2. Edit active lane schedule (content-only default omits due/recurrence and includes CAS instance id).
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="sched-1 수정"]')!)
    fireEvent.input(actionInput(), { target: { value: '{"kind":"compose","questions":10}' } })
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-submit-btn"]')!)
    })
    expect(calls[2]).toEqual({
      url: SCHEDULE_UPDATE_TOOL_PATH,
      body: {
        schedule_id: 'sched-1',
        expected_schedule_instance_id: 'inst-1',
        installation_id: 'quiz',
        action: { kind: 'compose', questions: 10 },
      },
    })
    await vi.waitFor(() => expect(container.textContent).toContain('"questions":10'))

    // 3. Cancel active schedule: blank reason blocked, valid reason posts expected_schedule_instance_id + reason.
    fireEvent.click(container.querySelector<HTMLButtonElement>('button[aria-label="sched-1 취소"]')!)
    fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-cancel-confirm-btn"]')!)
    expect(container.querySelector('[data-testid="addon-schedule-form-error"]')?.textContent).toContain('취소 이유')
    expect(calls).toHaveLength(3)

    fireEvent.input(container.querySelector<HTMLInputElement>('[data-testid="addon-schedule-cancel-reason"]')!, {
      target: { value: 'operator pause' },
    })
    await act(async () => {
      fireEvent.click(container.querySelector<HTMLButtonElement>('[data-testid="addon-schedule-cancel-confirm-btn"]')!)
    })
    expect(calls[3]).toEqual({
      url: SCHEDULE_CANCEL_TOOL_PATH,
      body: {
        schedule_id: 'sched-1',
        expected_schedule_instance_id: 'inst-1-v2',
        reason: 'operator pause',
      },
    })
    await vi.waitFor(() => expect(container.textContent).toContain('operator pause'))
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
