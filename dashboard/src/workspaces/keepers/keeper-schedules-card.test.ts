// @vitest-environment jsdom

// The Keeper Config tab lists the active schedules that wake the Keeper, and adds, edits and cancels
// one through the schedule tools.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import lookup from '../../api/fixtures/scheduled-automation-lookup-found.json'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { err, ok } from '../../lib/result'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import {
  extractObserverTopics, markStreamGap, observerFrame, resetObserverStateForTests, type ObserverFrame,
} from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { apiGet, apiMutate } from '../../core/transport'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlScheduleRequestFromRest,
  gqlScheduledAutomationPageData,
  gqlScheduledAutomationUnavailableData,
} from '../../test-support/gate-graphql'
import { scheduleGet } from '../../test-support/schedule-get'
import { KeeperSchedulesCard } from './keeper-schedules-card'

vi.mock(import('../../core/transport'), async (importOriginal) => ({
  ...(await importOriginal()),
  apiGet: vi.fn(),
  apiMutate: vi.fn(),
}))

// The event stream's subscribers, held here so a test can be the server.
const stream = vi.hoisted(() => ({
  frames: new Set<(frame: ObserverFrame) => void>(),
  reconnects: new Set<() => void>(),
}))
vi.mock(import('../../core/observer'), async (importOriginal) => ({
  ...(await importOriginal()),
  subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
    stream.frames.add(listener)
    return () => { stream.frames.delete(listener) }
  },
  subscribeObserverReconnect: (listener: () => void) => {
    stream.reconnects.add(listener)
    return () => { stream.reconnects.delete(listener) }
  },
}))

/** What the stream does with one announcement: the cache marks its topics stale and the subscribers hear it. */
function announce(data: Record<string, unknown>): void {
  const frame = observerFrame('message', JSON.stringify(data))
  act(() => {
    resourceCache.invalidateTopics(extractObserverTopics(frame))
    for (const listener of stream.frames) listener(frame)
  })
}
const scheduleChanged = {
  type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'scheduled_automation', scope: ['workspace'],
}
const otherQueueChanged = {
  type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'keeper_queue', scope: ['keeper', 'acme-porter'],
}

/** The stream came back after a gap: every cached value is stale and the subscribers hear it. */
function reconnect(): void {
  act(() => {
    resourceCache.invalidateAll()
    for (const listener of stream.reconnects) listener()
  })
}

const offline = (retryable: boolean) =>
  err({ kind: 'server', status: 503, code: 'unavailable', message: 'ledger offline', retryable })

/** Longer than the window in which the card folds reasons to read again into one read. */
const pastOneReadWindow = () => new Promise((resolve) => setTimeout(resolve, 700))
/** How long to wait for a read that starts at the end of that window. */
const afterReadWindow = { timeout: 4000 }

const KEEPER = 'acme-clerk'
const PAGE_VARS = { activeOnly: true, payloadTarget: `keeper:${KEEPER}`, cursor: null }

/** A ledger row that wakes [KEEPER], as the server lists it. [over] replaces fields of the row. */
function wake(id: string, title: string, over: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    ...lookup.request,
    schedule_id: id,
    schedule_instance_id: id + '-instance',
    payload_kind: 'masc.keeper_wake',
    payload: { kind: 'masc.keeper_wake', body: { keeper_name: KEEPER, message: 'Read the inbox.', title } },
    payload_target: 'keeper:' + KEEPER,
    payload_keeper_name: KEEPER,
    payload_summary: title,
    ...over,
  }
}

/** Answers every page read with [body] converted to `ScheduledAutomationPageQuery` GraphQL envelope. */
function answerPage(body: Record<string, unknown>): void {
  const unavailable = body.schedule_store_known === false || body.status !== 'ok' || !Array.isArray(body.requests)
  const data = unavailable
    ? gqlScheduledAutomationUnavailableData(
        typeof body.schedule_store_read_error === 'string' ? body.schedule_store_read_error : '예약 원장을 읽지 못했습니다.',
      )
    : gqlScheduledAutomationPageData(
        (body.requests as readonly Record<string, unknown>[]).map(gqlScheduleRequestFromRest),
        {
          payloadTargetSelector: PAGE_VARS.payloadTarget,
          requestCount: typeof body.request_count === 'number' ? body.request_count : (body.requests as unknown[]).length,
          truncated: body.truncated === true || (typeof body.request_count === 'number' && body.request_count > (body.requests as unknown[]).length),
          nextCursor: typeof body.next_cursor === 'string' ? body.next_cursor : null,
        },
      )
  vi.mocked(apiGet).mockImplementation((() => Promise.resolve(ok({ data }))) as never)
}

function listing(rows: readonly Record<string, unknown>[]): Record<string, unknown> {
  return { status: 'ok', requests: rows, request_count: rows.length }
}

const pagesAsked = () =>
  vi.mocked(apiGet).mock.calls.map((call) => parseGraphqlRequest(String(call[0]))?.vars)

function renderCard() {
  return render(html`<${KeeperSchedulesCard} keeperName=${KEEPER} />`)
}

const titles = (root: ParentNode) =>
  [...root.querySelectorAll('.kp-schedule-title')].map((node) => node.textContent)

/** The button that stands only while a read has failed or is slow. */
const readAgain = (root: ParentNode) => root.querySelector<HTMLButtonElement>('[data-testid="read-again"] button')

function button(root: ParentNode, label: string): HTMLButtonElement {
  const found = [...root.querySelectorAll('button')].find((node) => node.textContent?.trim() === label)
  if (!found) throw new Error(`no button labelled ${label}`)
  return found
}

/** The labels of the change buttons on the row of schedule [id]. */
const changes = (root: ParentNode, id: string) =>
  [...root.querySelectorAll(`[data-schedule-id="${id}"] .kp-schedule-actions button`)]
    .map((node) => node.textContent?.trim())

function field(name: string): HTMLInputElement | HTMLTextAreaElement {
  const found = document.querySelector<HTMLInputElement | HTMLTextAreaElement>(`.wk-schedule-form [name="${name}"]`)
  if (!found) throw new Error(`no dialog field named ${name}`)
  return found
}

function registered(input: unknown) {
  if (!isRecord(input) || typeof input.schedule_id !== 'string' || typeof input.due_at_iso !== 'string') {
    throw new Error('A schedule id and first run are required')
  }
  const due = Math.floor(Date.parse(input.due_at_iso) / 1000)
  return {
    ...lookup.request,
    schedule_id: input.schedule_id,
    schedule_instance_id: 'new-instance',
    requested_by: { id: makeSignedInSession().accountId, kind: 'human_operator' },
    scheduled_by: { id: makeSignedInSession().accountId, kind: 'human_operator' },
    prior_instance_ids: [],
    due_at: due, next_due_at: due, due_at_iso: input.due_at_iso, next_due_at_iso: input.due_at_iso,
    payload: { kind: 'masc.keeper_wake', body: { keeper_name: KEEPER, message: input.message } },
    recurrence: { kind: 'one_shot' }, recurrence_kind: 'one_shot', recurrence_summary: 'one shot',
    payload_kind: 'masc.keeper_wake', payload_target: 'keeper:' + KEEPER, payload_keeper_name: KEEPER,
  }
}

function submitDialog(): void {
  const form = document.querySelector('.wk-schedule-form')
  if (!form) throw new Error('the schedule dialog is not open')
  fireEvent.submit(form)
}

describe('Keeper schedules card', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    resetRouterForTests('/keepers')
    stream.frames.clear()
    stream.reconnects.clear()
    resourceCache.clearAll()
    vi.mocked(apiGet).mockReset()
    vi.mocked(apiMutate).mockReset()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
  })

  it('lists the active schedules whose target is this Keeper', async () => {
    answerPage(listing([wake('morning-brief', 'Morning brief'), wake('inbox-sweep', 'Inbox sweep')]))
    const view = renderCard()

    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief', 'Inbox sweep']))
    expect(pagesAsked()).toEqual([PAGE_VARS])
    const first = view.container.querySelector('[data-schedule-id="morning-brief"]')
    expect(first?.querySelector('.kp-schedule-repeat')?.textContent).toBe('1분마다')
    expect(first?.querySelector('.wk-badge')?.textContent).toBe('다음 예정')
    expect(first?.querySelector('time')?.getAttribute('datetime')).toBe('1970-01-01T00:04:20.000Z')
    expect(view.container.querySelector('.kp-pill')?.textContent).toBe('활성 2건')
  })

  it('says so when the Keeper has none, and when the ledger does not read', async () => {
    answerPage(listing([]))
    const view = renderCard()
    await waitFor(() => expect(view.container.textContent).toContain('이 Keeper를 깨우는 활성 예약이 없습니다.'))

    answerPage({ status: 'ok', schedule_store_known: false, requests: [] })
    announce(scheduleChanged)
    await waitFor(() => expect(view.container.querySelector('[role="alert"]')?.textContent)
      .toBe('예약 조회 불가 · 예약 원장을 읽지 못했습니다.'), afterReadWindow)

    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    fireEvent.click(readAgain(view.container)!)
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))
  })

  it('keeps the time and status visible when folded and closes only the focused schedule on Escape', async () => {
    answerPage(listing([wake('brief', 'Morning brief'), wake('sweep', 'Inbox sweep')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toHaveLength(2))
    const [brief, sweep] = view.container.querySelectorAll<HTMLDetailsElement>('.kp-schedule details')
    const control = brief!.querySelector('summary')!
    expect(brief!.open).toBe(false)
    expect(control.querySelector('time')).not.toBeNull()
    expect(control.querySelector('.wk-badge')).not.toBeNull()
    expect(control.querySelector('button')).toBeNull()
    expect(fireEvent.keyDown(control, { key: 'Enter', repeat: true })).toBe(false)
    fireEvent.click(control)
    fireEvent.click(sweep!.querySelector('summary')!)
    const action = button(brief!, '수정')
    action.focus()
    fireEvent.keyDown(action, { key: 'Escape', isComposing: true })
    expect(brief!.open).toBe(true)
    expect(fireEvent.keyDown(action, { key: 'Escape' })).toBe(false)
    expect(brief!.open).toBe(false)
    expect(sweep!.open).toBe(true)
    expect(document.activeElement).toBe(control)
    expect(apiMutate).not.toHaveBeenCalled()
  })

  it('adds a schedule for this Keeper and reads the list again', async () => {
    answerPage(listing([]))
    const view = renderCard()
    await waitFor(() => expect(pagesAsked()).toHaveLength(1))

    fireEvent.click(button(view.container, '새 예약'))
    expect((field('keeper') as HTMLInputElement).value).toBe(KEEPER)
    fireEvent.change(field('message'), { target: { value: 'Summarise the inbox.' } })
    fireEvent.change(document.querySelector('.wk-schedule-form input[type="date"]')!, { target: { value: '2030-01-02' } })
    fireEvent.change(field('when'), { target: { value: '03:04' } })

    vi.mocked(apiMutate).mockImplementation(async (_method, _url, input) => {
      const data = registered(input)
      answerPage(listing([wake(data.schedule_id, 'Inbox summary', { ...data, payload_summary: 'Inbox summary' })]))
      return ok({ ok: true, data }) as never
    })
    submitDialog()

    await waitFor(() => expect(titles(view.container)).toEqual(['Inbox summary']))
    expect(apiMutate).toHaveBeenCalledTimes(1)
    const [method, path, body] = vi.mocked(apiMutate).mock.calls[0]!
    expect([method, path]).toEqual(['POST', '/api/v1/tools/masc_schedule_create'])
    expect(body).toEqual({
      schedule_id: expect.any(String),
      keeper_name: KEEPER,
      message: 'Summarise the inbox.',
      recurrence_kind: 'one_shot',
      due_at_iso: new Date('2030-01-02T03:04').toISOString(),
    })
    expect(document.querySelector('.wk-schedule-form')).toBeNull()
    const create = button(view.container, '새 예약')
    expect(document.activeElement).toBe(create)
    expect(fireEvent.keyDown(create, { key: 'Enter', repeat: true })).toBe(false)
    expect(fireEvent.keyDown(create, { key: 'Enter', repeat: true, isComposing: true })).toBe(true)
  })

  it('lets the operator correct only the Keeper spelling after a refusal before storage', async () => {
    answerPage(listing([]))
    const view = renderCard()
    await waitFor(() => expect(pagesAsked()).toHaveLength(1))
    fireEvent.click(button(view.container, '새 예약'))
    fireEvent.change(field('keeper'), { target: { value: 'Porter' } })
    fireEvent.change(field('message'), { target: { value: 'Do not lose this prompt' } })
    fireEvent.change(document.querySelector('.wk-schedule-form input[type="date"]')!, { target: { value: '2030-01-02' } })
    fireEvent.change(field('when'), { target: { value: '03:04' } })
    vi.mocked(apiMutate).mockImplementation(async (_method, _url, input) => {
      const data = registered(input)
      if (isRecord(input) && input.keeper_name === 'Porter') {
        return err({ kind: 'validation', status: 400, code: null, message: 'Invalid Keeper name', retryable: false,
          body: { ok: false, data: { status: 'error', message: 'Invalid Keeper name' },
            schedule_creation: { schedule_id: data.schedule_id, tool_name: 'masc_schedule_create',
              effect_disposition: 'proven_pre_effect' } } }) as never
      }
      return ok({ ok: true, data }) as never
    })
    submitDialog()
    await waitFor(() => expect(document.querySelector('.wk-schedule-form [role="alert"]')).not.toBeNull())
    expect(field('message').value).toBe('Do not lose this prompt')
    expect(field('keeper').matches(':disabled')).toBe(false)
    expect(apiMutate).toHaveBeenCalledTimes(1)
    fireEvent.change(field('keeper'), { target: { value: KEEPER } })
    submitDialog()
    await waitFor(() => expect(document.querySelector('.wk-schedule-form')).toBeNull())
    const calls = vi.mocked(apiMutate).mock.calls
    expect(calls).toHaveLength(2)
    const first = calls[0]![2]
    expect(first).toMatchObject({ keeper_name: 'Porter', message: 'Do not lose this prompt' })
    if (!isRecord(first)) throw new Error('Expected a creation request')
    expect(calls[1]![2]).toEqual({ ...first, keeper_name: KEEPER })
  })

  it('keeps the id and the message when a success lacks a row, then recognizes the earlier creation', async () => {
    answerPage(listing([]))
    const view = renderCard()
    await waitFor(() => expect(pagesAsked()).toHaveLength(1))
    fireEvent.click(button(view.container, '새 예약'))
    fireEvent.change(field('message'), { target: { value: 'Only once' } })
    fireEvent.change(document.querySelector('.wk-schedule-form input[type="date"]')!, { target: { value: '2030-01-02' } })
    fireEvent.change(field('when'), { target: { value: '03:04' } })
    vi.mocked(apiMutate).mockResolvedValueOnce(ok({ ok: true, data: {} }) as never)
    submitDialog()
    await waitFor(() => expect(document.querySelector('.wk-schedule-form [role="alert"]')).not.toBeNull())
    expect(field('message').value).toBe('Only once')
    expect(shellToasts.value).toEqual([])
    expect(apiMutate).toHaveBeenCalledTimes(1)
    const input = vi.mocked(apiMutate).mock.calls[0]![2]
    const existing = registered(input)
    const reads: string[] = []
    const actor = { kind: 'human_operator', id: makeSignedInSession().accountId }
    const answers = [
      { requested_by: actor, scheduled_by: { ...actor, id: 'another-operator' } },
      { requested_by: { ...actor, kind: 'automated_actor' }, scheduled_by: actor },
      { requested_by: actor, scheduled_by: actor },
    ]
    const request = vi.spyOn(globalThis, 'fetch').mockImplementation(async (_url, init) =>
      scheduleGet(JSON.parse(String(init?.body)), id => {
        reads.push(id)
        return { ...existing, ...answers.shift() }
      }))
    try {
      for (let index = 1; index <= 3; index++) {
        await waitFor(() => expect(button(document.body, '등록 결과 확인').getAttribute('aria-disabled')).toBe('false'))
        expect(field('message').value).toBe('Only once')
        submitDialog()
        await waitFor(() => expect(reads).toHaveLength(index))
      }
      await waitFor(() => expect(document.querySelector('.wk-schedule-form')).toBeNull())
    } finally {
      request.mockRestore()
    }
    expect(apiMutate).toHaveBeenCalledTimes(1)
    expect(reads).toEqual(Array(3).fill(existing.schedule_id))
    expect(shellToasts.value.map(t => t.tone)).toEqual(['info'])
  })

  it('cancels a schedule by its id and the instance it expects, and keeps the dialog on a refusal', async () => {
    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))

    fireEvent.click(button(view.container, '예약 취소'))
    const close = button(document.body, '닫기')
    expect(document.activeElement).toBe(close)
    expect(fireEvent.keyDown(close, { key: 'Enter', repeat: true })).toBe(false)
    fireEvent.change(field('reason'), { target: { value: 'No longer needed.' } })
    // Someone else edited the schedule first: the ledger refuses, and the list reads the new instance.
    answerPage(listing([wake('morning-brief', 'Morning brief', { schedule_instance_id: 'edited-instance' })]))
    vi.mocked(apiMutate).mockResolvedValue(
      err({ kind: 'conflict_cas', status: 409, code: 'conflict', message: '다른 변경이 먼저 적용되었습니다.', retryable: false }) as never,
    )
    submitDialog()
    await waitFor(() => expect(document.querySelector('.wk-schedule-form [role="alert"]')?.textContent)
      .toBe('다른 변경이 먼저 적용되었습니다.'))
    expect(vi.mocked(apiMutate).mock.calls.at(-1)).toEqual(['POST', '/api/v1/tools/masc_schedule_cancel', {
      reason: 'No longer needed.',
      schedule_id: 'morning-brief',
      expected_schedule_instance_id: 'morning-brief-instance',
    }, expect.objectContaining({ decode: expect.any(Function) })])
    await waitFor(() => expect(pagesAsked()).toEqual([PAGE_VARS, PAGE_VARS]))

    fireEvent.click(button(document.body, '닫기'))
    await waitFor(() => expect(button(view.container, '예약 취소').disabled).toBe(false))
    const cancel = button(view.container, '예약 취소')
    cancel.focus()
    fireEvent.click(cancel)
    fireEvent.change(field('reason'), { target: { value: 'No longer needed.' } })
    answerPage(listing([]))
    const cancelled_by = { id: 'operator', kind: 'human_operator' }
    const reason = 'No longer needed.'
    const schedule = wake('morning-brief', 'Morning brief', {
      status: 'cancelled', schedule_instance_id: 'edited-instance', cancelled_at: 120,
      next_due_at: null, cancellation: { cancelled_by, reason },
    })
    vi.mocked(apiMutate).mockResolvedValue(ok({ ok: true, data: { status: 'ok', reason, schedule, cancelled_by } }) as never)
    submitDialog()
    await waitFor(() => expect(document.querySelector('.wk-schedule-form')).toBeNull())
    expect(vi.mocked(apiMutate).mock.calls.at(-1)).toEqual(['POST', '/api/v1/tools/masc_schedule_cancel', {
      reason: 'No longer needed.',
      schedule_id: 'morning-brief',
      expected_schedule_instance_id: 'edited-instance',
    }, expect.objectContaining({ decode: expect.any(Function) })])
    await waitFor(() => expect(titles(view.container)).toEqual([]))
    expect(document.activeElement).toBe(view.getByRole('region', { name: '이 Keeper의 예약' }))
  })

  it('edits a schedule through the update tool, naming its id and the instance it expects', async () => {
    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))

    fireEvent.click(button(view.container, '수정'))
    expect((field('message') as HTMLTextAreaElement).value).toBe('Read the inbox.')
    fireEvent.change(field('message'), { target: { value: 'Read the inbox and the calendar.' } })
    const data = wake('morning-brief', 'Morning brief', {
      schedule_instance_id: 'edited-instance', edited_at: 120, prior_instance_ids: [],
      payload: { kind: 'masc.keeper_wake', body: {
        keeper_name: KEEPER, title: 'Morning brief', message: 'Read the inbox and the calendar.',
      } },
    })
    vi.mocked(apiMutate).mockResolvedValue(ok({ ok: true, data }) as never)
    submitDialog()

    await waitFor(() => expect(document.querySelector('.wk-schedule-form')).toBeNull())
    expect(vi.mocked(apiMutate).mock.calls).toEqual([['POST', '/api/v1/tools/masc_schedule_update', {
      keeper_name: KEEPER,
      message: 'Read the inbox and the calendar.',
      title: 'Morning brief',
      schedule_id: 'morning-brief',
      expected_schedule_instance_id: 'morning-brief-instance',
    }, expect.objectContaining({ decode: expect.any(Function) })]])
    expect(shellToasts.value.map((toast) => toast.message)).toEqual(['예약을 수정했습니다.'])
  })

  it('offers a change only where the schedule screen does', async () => {
    answerPage(listing([
      wake('waiting', 'Waiting'),
      wake('reached', 'Reached', { status: 'due' }),
      // The dialog cannot show this one whole, and an edit would send it back without what it cannot show.
      wake('unread', 'Unread', {
        payload: { kind: 'masc.keeper_wake', body: { keeper_name: KEEPER, message: 'Read the inbox.', delivery: 'brand_new_delivery' } },
      }),
      wake('delivering', 'Delivering', { status: 'running' }),
      wake('unknown', 'Unknown', { status: 'brand_new_status' }),
      wake('no-instance', 'No instance', { schedule_instance_id: null }),
    ]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toHaveLength(6))

    expect(changes(view.container, 'waiting')).toEqual(['수정', '예약 취소'])
    expect(changes(view.container, 'reached')).toEqual(['수정', '예약 취소'])
    expect(changes(view.container, 'unread')).toEqual(['예약 취소'])
    expect(changes(view.container, 'delivering')).toEqual([])
    expect(changes(view.container, 'unknown')).toEqual([])
    const unnamed = [...view.container.querySelectorAll<HTMLButtonElement>('[data-schedule-id="no-instance"] button')]
    expect(unnamed.map((node) => [node.textContent?.trim(), node.disabled])).toEqual([['수정', true], ['예약 취소', true]])
    // Every row has the same two buttons, so each one names its schedule.
    expect([...view.container.querySelectorAll('[data-schedule-id="waiting"] button')].map((node) => node.getAttribute('aria-label')))
      .toEqual(['Waiting 수정', 'Waiting 예약 취소'])
  })

  it('leaves no dialog waiting on a write that outlives its session', async () => {
    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))

    fireEvent.click(button(view.container, '예약 취소'))
    fireEvent.change(field('reason'), { target: { value: 'No longer needed.' } })
    let answer!: (reply: unknown) => void
    vi.mocked(apiMutate).mockReturnValue(new Promise((resolve) => { answer = resolve }) as never)
    submitDialog()
    const saving = button(document.body, '저장 중…')
    expect(document.activeElement).toBe(saving)
    expect(saving.getAttribute('aria-disabled')).toBe('true')
    fireEvent.click(saving)
    expect(apiMutate).toHaveBeenCalledTimes(1)

    act(() => { bumpSessionEpoch() })
    await waitFor(() => expect(document.querySelector('.wk-schedule-form')).toBeNull())
    await act(async () => { answer(ok({ ok: true, data: {} })) })
    expect(document.querySelector('.wk-schedule-form')).toBeNull()
    expect(shellToasts.value).toEqual([])

    // The next session opens a dialog of its own, not one held busy by the write before it.
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))
    fireEvent.click(button(view.container, '새 예약'))
    expect(button(document.body, '예약 등록').disabled).toBe(false)
  })

  it('opens the whole history of this Keeper', async () => {
    answerPage(listing([]))
    const view = renderCard()
    await waitFor(() => expect(pagesAsked()).toHaveLength(1))

    fireEvent.click(button(view.container, '전체 이력'))
    expect(currentRoute.value.path).toBe('/work/schedules')
    expect(currentRoute.value.query).toEqual({ keeper: KEEPER, history: '1' })
  })

  it('says how many active schedules it does not list', async () => {
    answerPage({ ...listing([wake('morning-brief', 'Morning brief')]), request_count: 3 })
    const view = renderCard()
    await waitFor(() => expect(view.container.querySelector('[role="note"]')?.textContent?.trim())
      .toBe('활성 예약 3건 중 1건을 표시합니다. 나머지는 전체 이력에서 볼 수 있습니다.'))
  })

  it('reads again when the server announces a schedule change', async () => {
    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))

    answerPage(listing([wake('morning-brief', 'Morning brief'), wake('inbox-sweep', 'Inbox sweep')]))
    announce(scheduleChanged)
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief', 'Inbox sweep']), afterReadWindow)
    expect(pagesAsked()).toEqual([PAGE_VARS, PAGE_VARS])
  })

  it('reads again when the stream comes back maybe behind, however fresh the last read is', async () => {
    answerPage(listing([wake('s-1', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))

    // A drop says nothing about the ledger: the rows stay current and keep their changes on offer.
    act(() => { markStreamGap('observer_eof') })
    await pastOneReadWindow()
    expect(pagesAsked()).toHaveLength(1)
    expect(button(view.container, '예약 취소').disabled).toBe(false)

    // The announcement of this change is among the events the stream may have missed.
    answerPage(listing([wake('s-1', 'Morning brief'), wake('s-2', 'Inbox sweep')]))
    reconnect()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief', 'Inbox sweep']), afterReadWindow)
  })

  it('reads at most once per window through a burst of queue changes of other Keepers', async () => {
    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))

    // Ten announcements spread over time: without the window each one is a read of its own.
    const began = Date.now()
    for (let sent = 0; sent < 10; sent += 1) {
      announce(otherQueueChanged)
      await new Promise((resolve) => setTimeout(resolve, 20))
    }
    const windows = Math.floor((Date.now() - began) / WORK_READ_COALESCE_MS) + 1
    await pastOneReadWindow()
    const readAgain = pagesAsked().length - 1
    expect(readAgain).toBeGreaterThanOrEqual(1)
    expect(readAgain).toBeLessThanOrEqual(windows)
    expect(windows).toBeLessThan(10)
  })

  it('reads again after a read that failed, on an announcement and on a reconnect', async () => {
    vi.mocked(apiGet).mockResolvedValue(offline(false) as never)
    const view = renderCard()
    await waitFor(() => expect(view.container.querySelector('[role="alert"]')?.textContent).toBe('예약 조회 실패: ledger offline'))

    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    announce(scheduleChanged)
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']), afterReadWindow)

    vi.mocked(apiGet).mockResolvedValue(offline(false) as never)
    announce(scheduleChanged)
    await waitFor(() => expect(view.container.querySelector('[role="alert"]')?.textContent).toBe('예약 조회 실패: ledger offline'), afterReadWindow)

    answerPage(listing([wake('inbox-sweep', 'Inbox sweep')]))
    reconnect()
    await waitFor(() => expect(titles(view.container)).toEqual(['Inbox sweep']), afterReadWindow)
  })

  it('keeps the rows through a failed re-read, says so, and offers no change until a read succeeds', async () => {
    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))
    expect(readAgain(view.container)).toBeNull()
    const kept = () => view.container.querySelector('[data-testid="keeper-schedules-kept"]')?.textContent?.trim()

    vi.mocked(apiGet).mockResolvedValue(offline(true) as never)
    announce(scheduleChanged)
    await waitFor(() => expect(kept()).toBe('마지막 조회 · 갱신 실패: ledger offline'), afterReadWindow)
    expect(titles(view.container)).toEqual(['Morning brief'])
    expect([button(view.container, '수정').disabled, button(view.container, '예약 취소').disabled]).toEqual([true, true])
    // The failure stands until something new happens: it is not a reason to ask again.
    const asked = pagesAsked().length
    await pastOneReadWindow()
    expect(pagesAsked()).toHaveLength(asked)

    answerPage(listing([wake('morning-brief', 'Morning brief')]))
    fireEvent.click(readAgain(view.container)!)
    await waitFor(() => expect(kept()).toBeUndefined())
    expect([button(view.container, '수정').disabled, button(view.container, '예약 취소').disabled]).toEqual([false, false])
  })

  it('sends nothing and offers no change to a session that is not a member', () => {
    authSession.value = makePlayerSession()
    const view = renderCard()
    expect(apiGet).not.toHaveBeenCalled()
    expect(view.container.textContent).toContain('예약 조회는 작업 공간 구성원 로그인 후 사용할 수 있습니다.')
    expect(view.container.querySelectorAll('button')).toHaveLength(0)
  })

  it('tells a session that reads but cannot write why it offers no change', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', contentAccess: 'shared_read_only' })
    answerPage(listing([wake('s-1', 'Morning brief')]))
    const view = renderCard()
    await waitFor(() => expect(titles(view.container)).toEqual(['Morning brief']))

    expect(view.container.querySelector('[data-testid="keeper-schedules-read-only"]')?.textContent?.trim())
      .toBe('이 서버에서는 예약을 추가·수정·취소할 수 없습니다.')
    expect(changes(view.container, 's-1')).toEqual([])
    expect([...view.container.querySelectorAll('button')].map((node) => node.textContent?.trim())).not.toContain('새 예약')
  })
})
