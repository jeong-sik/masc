// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'
import { isUuid } from '../../lib/uuid'
import { modelJobPath } from '../../routes/paths'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { gqlScheduledAutomationPageData, gqlScheduledAutomationUnavailableData, gqlScheduleRequestFromRest } from '../../test-support/gate-graphql'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { laneAddonsRelayData, type LaneAddonFixtureDeclaration } from '../../test-support/lane-addons-graphql'
import { makeAccount, makeJob, makeOrder, makeService, makeSettings, makeStep } from '../../test-support/model-settings'
import { RoutedScreen } from '../../test-support/routed-screen'
import { AddonsTab } from './addons-tab'
import { AddonSchedulesCard, SCHEDULE_CANCEL_TOOL_PATH, SCHEDULE_CREATE_TOOL_PATH, SCHEDULE_UPDATE_TOOL_PATH } from './addon-schedules-card'
import { THEME_BRIEF_LIMIT, THEME_STUDIO_PACKAGE } from './theme-studio-contract'
import { scheduleGet } from '../../test-support/schedule-get'
import { cancelledLane, storedLane } from '../../test-support/lane-schedule'
import type { LaneAddonInstanceRow } from './types'

const operator = makeSignedInSession()
const installation = 'morning-room'
const job = `${installation}/palette`
const modelPath = '/api/v1/runtime/models'
const instantPath = '/api/v1/lane-addons/actions'
const target = `lane:${installation}`
const daily = { kind: 'daily', hour: 9, minute: 0, second: 0, timezone: 'Asia/Seoul' }
const pkg = {
  id: THEME_STUDIO_PACKAGE, outputs: {}, action_tool: 'lane_act', exported_tools: [], contributions: ['derive', 'act'],
  refresh_policy: 'every_hint', model_access: 'disabled', exact_outputs: { palette: {} },
}

interface Fixture {
  worker?: Partial<LaneAddonInstanceRow> | null
  declaration?: Partial<LaneAddonFixtureDeclaration>
  create?: (id: string) => Response
  lookup?: (id: string) => unknown
  edit?: () => void
  cancel?: () => void
  check?: () => Promise<Response>
}

function rack({ worker = {}, declaration }: Fixture, retained: boolean) {
  const instance_id = 'worker-2'
  const studio = {
    instance_id, title: '색 작업실', run_id: 'gallery', visibility: { kind: 'operator' }, binding: { sources: [], records: [] },
    package: pkg,
  }
  return laneAddonsRelayData({
    configuration: { directory: 'addons', complete: true, issues: [], declarations: [{
      ...studio, id: installation, enabled: true, source_path: 'morning.toml', source_revision: 'source',
      desired_revision: 'first', applied_revision: 'first', application: { kind: 'applied', instance_id },
      ...declaration,
    }] },
    instances: !worker || (worker.runtime_presence === 'retained' && !retained) ? [] : [{
      ...studio, addon_id: THEME_STUDIO_PACKAGE, incarnation: 'worker-first', revision: 'first',
      configuration: { id: installation, revision: 'first' }, runtime_presence: 'live', stopping: false,
      phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0,
      action_schema: {
        type: 'object', title: '지금 만들기', additionalProperties: false, required: ['kind', 'brief'],
        properties: { kind: { type: 'string', const: 'compose' }, brief: { type: 'string', minLength: 1, maxLength: THEME_BRIEF_LIMIT } },
      },
      ...worker,
    }],
  })
}

function saved(id: string, brief: string, {
  actor = operator.accountId, kind = 'human_operator', installationId = installation,
  instance = `original-${id}`, status = 'scheduled', recurrence = daily, due = '2026-12-28T00:00:00Z',
} = {}) {
  return gqlScheduleRequestFromRest({
    schedule_id: id, schedule_instance_id: instance, status,
    requested_at_iso: '2026-12-27T23:59:00Z', due_at_iso: due, next_due_at_iso: status === 'scheduled' ? due : null,
    requested_by: { id: actor, kind }, recurrence, recurrence_kind: recurrence.kind,
    payload_target: `lane:${installationId}`, payload: { kind: 'masc.lane_act',
      body: { installation_id: installationId, action: { kind: 'compose', brief } } },
  })
}

function schedules(...rows: readonly Record<string, unknown>[]) {
  return Response.json({ data: gqlScheduledAutomationPageData(rows, { activeOnlySelector: false, payloadTargetSelector: target }) })
}

function serve(read: () => Response | Promise<Response> = () => schedules(), fixture: Fixture = {}) {
  const writes: { path: string; body: Record<string, unknown> }[] = []
  const reads: string[] = []
  const order = makeOrder('main', [makeStep('example', 'dawn'), makeStep('example', 'noon')])
  let settings = makeSettings({ orders: [order], services: [makeService('example', [makeAccount('a', 0)])],
    jobs: [makeJob(job, [], { lacks: 'TABLE' })] })
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const path = new URL(String(input), 'http://localhost').pathname
    const gql = parseGraphqlRequest(input, init)
    if (gql?.op === 'LaneAddonsRelayQuery') return Response.json(rack(fixture, gql.vars.includeRetained === true))
    if (gql?.op === 'modelsScreenQuery') {
      reads.push(gql.op)
      return Response.json({ data: { modelSettings: settings } })
    }
    if (gql?.op === 'ScheduledAutomationPageQuery') {
      reads.push(String(gql.vars.payloadTarget))
      return gql.vars.payloadTarget === target ? read() : Response.json({}, { status: 400 })
    }
    if (path === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (path === '/api/v1/lane-addons/subscriptions') return Response.json({ subscriptions: [], revision: 'source' })
    if (path === instantPath && init?.method !== 'POST' && fixture.check) return fixture.check()
    if (init?.method !== 'POST' || gql) return Response.json({})
    const body: unknown = JSON.parse(String(init.body))
    if (!isRecord(body)) throw new Error('Expected an object in the request')
    if (path === '/mcp' && fixture.lookup) return scheduleGet(body, fixture.lookup)
    writes.push({ path, body })
    if (path === modelPath) {
      settings = { ...settings, revision: 'r2', jobs: [makeJob(job, order.steps, { answersNow: order.answersNow })] }
      return Response.json({ revision: settings.revision, undo: null, warnings: [], keys_left: [] })
    }
    if (path === instantPath && fixture.check) return Response.json({ ...body, incarnation: body.expected_incarnation, state: 'queued' })
    if (path === instantPath) return Response.json({ ...body, incarnation: body.expected_incarnation, state: 'confirmed', result: {} })
    if (path === SCHEDULE_CREATE_TOOL_PATH && fixture.create) {
      if (typeof body.schedule_id !== 'string') throw new Error('Missing schedule id')
      return fixture.create(body.schedule_id)
    }
    const now = Date.parse('2026-12-27T23:59:00Z')
    if (path === SCHEDULE_CANCEL_TOOL_PATH) {
      fixture.cancel?.()
      return Response.json({ ok: true, data: cancelledLane(body, operator.accountId, now) })
    }
    const editing = path === SCHEDULE_UPDATE_TOOL_PATH
    if (editing) fixture.edit?.()
    else if (path !== SCHEDULE_CREATE_TOOL_PATH) return Response.json({}, { status: 404 })
    const data = storedLane(body, editing ? 'edited' : 'created', operator.accountId, now, Date.parse('2026-12-28T00:00:00Z'), daily)
    return Response.json({ ok: true, data }, { status: editing ? 200 : 201 })
  })
  return { reads, writes }
}

function openInstallation() {
  return render(html`<${RoutedScreen} screen=${AddonsTab} subroute="addons" entityId=${installation}
    onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
}

function scheduleCard(canCompose = true) {
  return html`<${AddonSchedulesCard} installationId=${installation} canAdmin
    paletteSchedule=${{ operator: operator.accountId, canCompose }} />`
}

function openSchedules() {
  return render(scheduleCard())
}

function beginDaily(view: ReturnType<typeof openSchedules>, brief: string) {
  fireEvent.click(view.getByTestId('addon-schedule-new-btn'))
  const form = within(view.getByTestId('addon-schedule-form'))
  fireEvent.input(form.getByLabelText('팔레트 설명'), { target: { value: brief } })
  fireEvent.click(form.getByRole('button', { name: '매일' }))
  fireEvent.change(form.getByLabelText('시간대'), { target: { value: daily.timezone } })
  return form.getByRole<HTMLButtonElement>('button', { name: '예약 등록' })
}

beforeEach(() => {
  authSession.value = operator
  bumpSessionEpoch()
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetShellStateForTests()
  resetAuthStateForTests()
})

it('keeps the manual form informed when its receipt is already being read', async () => {
  let finish!: (value: Response) => void
  const hold = new Promise<Response>(resolve => { finish = resolve })
  const check = vi.fn(() => hold)
  const { writes } = serve(undefined, { check })
  const view = openInstallation()
  const manual = await view.findByTestId('addon-action-form')
  const editor = within(manual)
  fireEvent.click(manual.closest('details')!.querySelector('summary')!)
  const submit = editor.getByRole('button', { name: '지금 만들기' })
  fireEvent.input(editor.getByRole('textbox'), { target: { value: '마지막 노을' } })
  fireEvent.click(submit)
  fireEvent.click(await view.findByRole('button', { name: '결과 조회' }))
  await waitFor(() => expect(check).toHaveBeenCalledOnce())
  fireEvent.click(submit)
  await view.findByText(/새 요청을 보내지 않았습니다/)
  expect(writes).toHaveLength(1)
  expect((editor.getByRole('textbox') as HTMLInputElement).value).toBe('마지막 노을')
  const { body } = writes[0]!
  await act(async () => finish(Response.json({ ...body, incarnation: body.expected_incarnation, state: 'confirmed', result: {} })))
  await waitFor(() => expect(view.queryByRole('button', { name: '결과 조회' })).toBeNull())
})

it('copies an order to this installation only and sends a fresh request for each explicit action', async () => {
  const { writes } = serve()
  const view = openInstallation()
  await view.findByTestId('addon-schedules-empty')
  const models = within(view.getByRole('region', { name: '팔레트 만들기' }))
  fireEvent.change(await models.findByRole('combobox', { name: '복사할 모델 순서' }), { target: { value: 'main' } })
  expect(writes).toEqual([])
  fireEvent.click(models.getByRole('button', { name: `${job} 모델 연결` }))
  const link = await models.findByRole('link', { name: /morning-room\/palette/ })
  expect(link.getAttribute('href')).toBe(`#${modelJobPath(job)}`)
  expect(writes).toEqual([{ path: modelPath, body: { expected_revision: 'r1', changes: [
    { change: 'set_job', job, enabled: true, steps: [{ service: 'example', model: 'dawn' }, { service: 'example', model: 'noon' }] },
  ] } }])

  const manual = view.getByTestId('addon-action-form')
  const editor = within(manual)
  fireEvent.click(manual.closest('details')!.querySelector('summary')!)
  const submit = editor.getByRole('button', { name: '지금 만들기' })
  for (const brief of ['   ', '해 뜰 무렵', '소나기']) {
    fireEvent.input(editor.getByRole('textbox'), { target: { value: brief } })
    await act(async () => fireEvent.click(submit))
    await waitFor(() => expect(submit.hasAttribute('disabled')).toBe(false))
  }
  const commands = writes.slice(1)
  expect(commands).toEqual(['해 뜰 무렵', '소나기'].map(brief => ({ path: instantPath, body: {
    instance_id: 'worker-2', expected_incarnation: 'worker-first', request_id: expect.any(String),
    action: { kind: 'compose', brief },
  } })))
  expect(commands[0]?.body.request_id).not.toBe(commands[1]?.body.request_id)
})

it.each([
  { reason: 'worker account', session: makeSignedInSession({ role: 'worker' }), declaration: {} },
  { reason: 'read-only workspace', session: makeSignedInSession({ contentAccess: 'shared_read_only' }), declaration: {} },
  { reason: 'shared declaration', session: operator, declaration: { visibility: { kind: 'shared' } } },
  { reason: 'no records binding', session: operator, declaration: { binding: { sources: [] } } },
  { reason: 'record grants', session: operator, declaration: { binding: { sources: [], records: [{ kind: 'wiki', source_id: 'wiki' }] } } },
])('keeps private settings and commands closed for $reason', async ({ session, declaration }) => {
  authSession.value = session
  const { reads, writes } = serve(undefined, { declaration })
  const view = openInstallation()
  await view.findByTestId('addon-overview')
  expect(view.queryByTestId('addon-schedules-card')).toBeNull()
  expect(view.queryByTestId('addon-action-form')).toBeNull()
  expect(view.queryByRole('region', { name: '팔레트 만들기' })).toBeNull()
  expect(reads).toEqual([])
  expect(writes).toEqual([])
})

const inactive = { enabled: false, instance_id: null, applied_revision: null, application: { kind: 'inactive' } }

it.each([
  { reason: 'stopped installation', fixture: { worker: null, declaration: inactive } },
  { reason: 'retained worker', fixture: { worker: { runtime_presence: 'retained' }, declaration: inactive } },
  { reason: 'failed worker', fixture: { worker: { phase: { kind: 'failed' } } } },
  { reason: 'shared worker', fixture: { worker: { visibility: { kind: 'shared' } } } },
  { reason: 'worker with grants', fixture: { worker: { binding: { sources: [], records: [{ kind: 'wiki' }] } } } },
  { reason: 'old worker', fixture: { worker: { configuration: { id: installation, revision: 'outdated' } } } },
  { reason: 'missing output', fixture: { worker: { package: { ...pkg, exact_outputs: {} } } } },
  { reason: 'no action tool', fixture: { worker: { package: { ...pkg, action_tool: null } } } },
  { reason: 'no advertised action', fixture: { worker: { action_schema: null } } },
] satisfies { reason: string; fixture: Fixture }[])('keeps cancellation available for a private declaration with $reason', async ({ fixture }) => {
  let status = 'scheduled'
  const { reads, writes } = serve(() => schedules(saved('sunrise', '아침 안개', { status })), {
    ...fixture, cancel: () => { status = 'cancelled' },
  })
  const view = openInstallation()
  const row = within(await view.findByTestId('addon-schedule-row'))
  expect(row.getByText(/^다음 예정/).querySelector('time')).not.toBeNull()
  expect(view.queryByTestId('addon-action-form')).toBeNull()
  expect(view.queryByRole('region', { name: '팔레트 만들기' })).toBeNull()
  expect(within(view.container).getByRole<HTMLButtonElement>('button', { name: '팔레트 예약하기' }).disabled).toBe(true)
  expect(row.getByRole<HTMLButtonElement>('button', { name: 'sunrise 수정' }).disabled).toBe(true)
  expect(reads).not.toContain('modelsScreenQuery')
  expect(writes).toEqual([])
  fireEvent.click(row.getByLabelText('sunrise 취소'))
  fireEvent.input(view.getByLabelText('취소 이유'), { target: { value: '더 만들지 않음' } })
  await act(async () => fireEvent.click(view.getByRole('button', { name: '예약 취소 확인' })))
  await waitFor(() => {
    const cancelled = within(view.getByTestId('addon-schedule-row'))
    expect(cancelled.queryByLabelText('sunrise 취소')).toBeNull()
    expect(cancelled.queryByText(/^다음 예정/)).toBeNull()
    expect(cancelled.getByText(/^마지막 예정 시각/).querySelector('time')).not.toBeNull()
  })
  expect(writes).toEqual([{ path: SCHEDULE_CANCEL_TOOL_PATH, body: {
    schedule_id: 'sunrise', expected_schedule_instance_id: 'original-sunrise', reason: '더 만들지 않음',
  } }])
})

it('blocks a draft already open when the palette output disappears', async () => {
  const { writes } = serve()
  const view = openSchedules()
  await view.findByTestId('addon-schedules-empty')
  const save = beginDaily(view, '푸른 오후')
  expect(save.disabled).toBe(false)
  view.rerender(scheduleCard(false))
  expect(save.disabled).toBe(true)
  fireEvent.submit(view.getByTestId('addon-schedule-form'))
  expect(writes).toEqual([])
})

it('distinguishes pending and unavailable schedules from zero, then accepts 400 Unicode scalars', async () => {
  let finish!: (answer: Response) => void
  const first = new Promise<Response>(resolve => { finish = resolve })
  let offline = true
  const { writes } = serve(() => offline ? first : schedules())
  const view = openSchedules()
  await view.findByTestId('addon-schedules-loading')
  const start = within(view.container).getByRole<HTMLButtonElement>('button', { name: '팔레트 예약하기' })
  expect(start.disabled).toBe(true)
  await act(async () => finish(Response.json({ data: gqlScheduledAutomationUnavailableData('offline') })))
  await view.findByTestId('addon-schedules-unavailable')
  expect(view.queryByTestId('addon-schedules-empty')).toBeNull()
  expect(start.disabled).toBe(true)
  offline = false
  fireEvent.click(view.getByTestId('addon-schedule-refresh-btn'))
  await view.findByTestId('addon-schedules-empty')
  fireEvent.click(start)
  const form = within(view.getByTestId('addon-schedule-form'))
  const field = form.getByLabelText('팔레트 설명')
  const save = form.getByRole<HTMLButtonElement>('button', { name: '예약 등록' })
  const limit = '🌊'.repeat(THEME_BRIEF_LIMIT)
  for (const brief of ['  \n', '\ud800', limit + '물']) {
    fireEvent.input(field, { target: { value: brief } })
    expect(save.disabled).toBe(true)
    fireEvent.click(save)
  }
  fireEvent.input(field, { target: { value: limit } })
  fireEvent.click(form.getByRole('button', { name: '매일' }))
  fireEvent.change(form.getByLabelText('시간대'), { target: { value: daily.timezone } })
  expect(writes).toEqual([])
  await act(async () => fireEvent.click(save))
  const id = writes[0]?.body.schedule_id
  expect(isUuid(id)).toBe(true)
  expect(writes).toEqual([{ path: SCHEDULE_CREATE_TOOL_PATH, body: {
    schedule_id: id, installation_id: installation, action: { kind: 'compose', brief: limit },
    recurrence_kind: daily.kind, recurrence_timezone: daily.timezone,
    recurrence_hour: daily.hour, recurrence_minute: daily.minute, recurrence_second: daily.second,
  } }])
})

it.each([false, true])('recovers a lost reply without creating another schedule (delayed read: %s)', async delayed => {
  const brief = '파도와 조약돌'
  const stored = new Set<string>()
  let visible = !delayed
  const { writes } = serve(() => schedules(...(visible ? [...stored].map(id => saved(id, brief)) : [])), {
    lookup(id) {
      if (!stored.has(id)) throw new Error('Wrong schedule ID')
      visible = true
      return storedLane({ schedule_id: id, installation_id: installation, action: { kind: 'compose', brief } },
        `original-${id}`, operator.accountId, Date.parse('2026-12-27T23:59:00Z'), Date.parse('2026-12-28T00:00:00Z'), daily)
    },
    create(id) {
      if (stored.has(id)) throw new Error('Retried a create instead of looking it up')
      stored.add(id)
      if (stored.size === 1) throw new TypeError('Lost reply after storing')
      return Response.json({ ok: true, data: { schedule_id: id } }, { status: 201 })
    },
  })
  const view = openSchedules()
  await view.findByTestId('addon-schedules-empty')
  const save = beginDaily(view, brief)
  await act(async () => fireEvent.click(save))
  if (delayed) {
    await view.findByTestId('addon-schedule-form-error')
    expect(writes).toHaveLength(1)
    expect(save.disabled).toBe(false)
    await act(async () => fireEvent.click(save))
  }
  await waitFor(() => expect(view.queryByTestId('addon-schedule-form')).toBeNull())
  const id = view.getByTestId('addon-schedule-row').getAttribute('data-schedule-id')
  expect(isUuid(id)).toBe(true)
  expect(writes.map(entry => entry.body.schedule_id)).toEqual([id])
  expect(stored.size).toBe(1)
  const another = beginDaily(view, brief)
  await act(async () => fireEvent.click(another))
  await waitFor(() => expect(view.getAllByTestId('addon-schedule-row')).toHaveLength(2))
  expect(writes.at(-1)?.body.schedule_id).not.toBe(id)
})

it.each([
  { reason: 'operator', change: { actor: 'another-operator' } },
  { reason: 'caller', change: { kind: 'automated_actor' } },
  { reason: 'installation', change: { installationId: 'elsewhere' } },
  { reason: 'action', change: {}, stored: '다른 설명' },
  { reason: 'time zone', change: { recurrence: { ...daily, timezone: 'UTC' } } },
  { reason: 'hour', change: { recurrence: { ...daily, hour: 8 } } },
  { reason: 'start date', change: { due: '2026-12-29T00:00:00Z' } },
  { reason: 'status', change: { status: 'cancelled' } },
])('does not confirm a lost reply against a different $reason', async ({ change, stored }) => {
  const brief = '햇빛'
  let row: Record<string, unknown> | null = null
  const { writes } = serve(() => row ? schedules(row) : schedules(), {
    create(id) {
      row = saved(id, stored ?? brief, change)
      throw new TypeError('Lost reply')
    },
  })
  const view = openSchedules()
  await view.findByTestId('addon-schedules-empty')
  const save = beginDaily(view, brief)
  await act(async () => fireEvent.click(save))
  await view.findByTestId('addon-schedule-form-error')
  expect(within(view.container).getByLabelText<HTMLTextAreaElement>('팔레트 설명').value).toBe(brief)
  expect(save.disabled).toBe(true)
  fireEvent.submit(view.getByTestId('addon-schedule-form'))
  expect(writes).toHaveLength(1)
})

it('edits and cancels the signed-in operator’s request without replacing the stored time or showing foreign briefs', async () => {
  let sunrise = saved('sunrise', '해 뜰 무렵')
  const { writes } = serve(() => schedules(
    sunrise,
    saved('other', 'foreign account', { actor: 'another-operator' }),
    saved('agent', 'foreign caller', { kind: 'automated_actor' }),
    saved('away', 'foreign installation', { installationId: 'elsewhere' }),
  ), { edit: () => { sunrise = saved('sunrise', '아침 안개', { instance: 'edited' }) } })
  const view = openSchedules()
  fireEvent.click(await view.findByLabelText('sunrise 수정'))
  expect(view.container.textContent).not.toContain('foreign')
  const form = within(view.getByTestId('addon-schedule-form'))
  const field = form.getByLabelText<HTMLTextAreaElement>('팔레트 설명')
  expect(field.value).toBe('해 뜰 무렵')
  expect(form.getByLabelText<HTMLSelectElement>('시간대').value).toBe(daily.timezone)
  fireEvent.input(field, { target: { value: '아침 안개' } })
  await act(async () => fireEvent.click(form.getByRole('button', { name: '변경 저장' })))
  const identity = { schedule_id: 'sunrise', expected_schedule_instance_id: 'original-sunrise' }
  expect(writes).toEqual([{ path: SCHEDULE_UPDATE_TOOL_PATH, body: {
    ...identity, installation_id: installation, action: { kind: 'compose', brief: '아침 안개' },
  } }])
  await waitFor(() => expect(view.queryByTestId('addon-schedule-form')).toBeNull())
  await waitFor(() => expect(view.container.textContent).toContain('아침 안개'))
  fireEvent.click(view.getByLabelText('sunrise 취소'))
  const cancel = within(view.getByTestId('addon-schedule-cancel-form'))
  fireEvent.input(cancel.getByLabelText('취소 이유'), { target: { value: '일정 중단' } })
  await act(async () => fireEvent.click(cancel.getByRole('button', { name: '예약 취소 확인' })))
  expect(writes[1]).toEqual({ path: SCHEDULE_CANCEL_TOOL_PATH, body: {
    schedule_id: 'sunrise', expected_schedule_instance_id: 'edited', reason: '일정 중단',
  } })
})
