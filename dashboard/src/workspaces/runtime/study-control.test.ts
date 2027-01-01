// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { gqlScheduledAutomationPageData } from '../../test-support/gate-graphql'
import {
  laneAddonActionStatusRelayData,
  laneAddonActionStatusRelayUnavailable,
  laneAddonActionStatusVars,
} from '../../test-support/lane-addons-graphql'
import { studyReceipt } from '../../test-support/lane-schedule'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { SCHEDULE_CREATE_TOOL_PATH } from './addon-schedules-card'
import { StudyControl, studyInstallation } from './study-control'
import type { LaneAddonInstanceRow } from './types'
import { address } from './study.test-fixture'

const installation = 'study-a'

describe('a study installation', () => {
  const originalFetch = globalThis.fetch
  let sent: unknown[]

  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    bumpSessionEpoch()
    sent = []
    globalThis.fetch = async (input, init) => {
      const path = String(input)
      const gql = parseGraphqlRequest(input, init)
      if (gql?.op === 'ScheduledAutomationPageQuery') return Response.json({ data: gqlScheduledAutomationPageData([], {
        activeOnlySelector: false, payloadTargetSelector: gql.vars.payloadTarget,
      }) })
      if (path === SCHEDULE_CREATE_TOOL_PATH) {
        const body = JSON.parse(String(init?.body))
        sent.push(body)
        return Response.json({ ok: true, data: studyReceipt(body) }, { status: 201 })
      }
      return Response.json({}, { status: 404 })
    }
  })

  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    resetAuthStateForTests()
    resourceCache.clearAll()
    globalThis.fetch = originalFetch
  })

  function studySource(): LaneAddonInstanceRow {
    return {
      instance_id: address.instance_id, stopping: false, runtime_presence: 'live', configuration: { id: installation, revision: 'v1' },
      package: { presentation: { study: address, description: null, readings: [] } },
      binding: { timezone: 'Asia/Seoul' }, addon_id: 'quiz', title: '설계 퀴즈', incarnation: 'worker-1',
      run_id: 'study', revision: 'v1', observation_seq: 1, rows_count: 0, action_schema: null, phase: { kind: 'attached' },
    }
  }

  it('reports repository scope from the live installation only when the package offers it', async () => {
    const source = studySource()
    const schema = { properties: { repository_file_versions: { type: 'string', enum: ['all', 'last_read'] } } }
    const binding = { timezone: 'Asia/Seoul', records: [{ kind: 'repository', source_id: 'docs' }] }
    const pkg = { ...source.package, id: 'operator-quiz', binding_schema: schema }
    const send = vi.fn()
    const panel = (instance: LaneAddonInstanceRow) => html`<${StudyControl}
      study=${studyInstallation(instance, installation, [])} instance=${instance}
      send=${send} refresh=${vi.fn()} unavailable=${null} canAdmin onChanged=${vi.fn()} />`
    const view = render(panel({ ...source, binding, package: pkg }))
    await view.findByTestId('addon-schedules-empty')
    expect(view.getByText('새 회차의 저장소 파일 · 모든 버전')).toBeTruthy()
    view.rerender(panel({ ...source, binding: { ...binding, repository_file_versions: 'last_read' }, package: pkg }))
    expect(view.getByText('새 회차의 저장소 파일 · 마지막으로 읽은 버전만')).toBeTruthy()
    fireEvent.click(within(view.getByRole('region', { name: 'World 학습' })).getByRole('button', { name: '오답 다시 풀기' }))
    expect(view.queryByText(/새 회차의 저장소 파일/)).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '직접 설명하기' }))
    for (const input of [
      { ...source, binding },
      { ...source, binding, package: { ...pkg, id: 'other' } },
      { ...source, binding, package: { ...pkg, binding_schema: {} } },
      { ...source, package: pkg },
      { ...source, package: pkg, binding: { ...binding, repository_file_versions: 'invalid' } },
    ]) {
      view.rerender(panel(input))
      expect(view.queryByText(/새 회차의 저장소 파일/)).toBeNull()
    }
    expect(send).not.toHaveBeenCalled()
    expect(sent).toEqual([])
  })

  it('copies only the plan chosen at opening and keeps it across a worker change', async () => {
    const source = studySource()
    const send = vi.fn()
    const onChanged = vi.fn()
    const controls = (instance: LaneAddonInstanceRow) => html`<${StudyControl}
      study=${studyInstallation(instance, installation, [])} instance=${instance}
      send=${send} refresh=${vi.fn()} unavailable=${null} canAdmin onChanged=${onChanged} />`
    const view = render(controls(source))
    await view.findByTestId('addon-schedules-empty')
    const round = within(view.getByRole('region', { name: 'World 학습' }))
    fireEvent.click(round.getByRole('button', { name: '직접 설명하기' }))
    fireEvent.input(round.getByLabelText('문제 수'), { target: { value: '4' } })
    const hours = round.getByLabelText('처음 읽을 기간 (시간)')
    fireEvent.input(hours, { target: { value: '-1' } })
    const create = view.getByRole('button', { name: '출제 예약하기' })
    fireEvent.click(create)
    expect(view.queryByTestId('addon-schedule-form')).toBeNull()
    fireEvent.input(hours, { target: { value: '48' } })
    fireEvent.click(create)
    fireEvent.click(round.getByRole('button', { name: '오답 다시 풀기' }))
    fireEvent.input(round.getByLabelText('문제 수'), { target: { value: '2' } })
    view.rerender(controls({ ...source, incarnation: 'worker-2' }))
    const scheduled = within(view.getByRole('group', { name: '예약할 문제' }))
    expect(scheduled.getByRole('button', { name: '직접 설명하기', pressed: true })).toBeTruthy()
    expect(scheduled.getByLabelText<HTMLInputElement>('문제 수').value).toBe('4')
    expect(scheduled.getByLabelText<HTMLInputElement>('처음 읽을 기간 (시간)').value).toBe('48')
    expect(sent).toEqual([])
    await act(async () => fireEvent.click(view.getByRole('button', { name: '예약 등록' })))
    expect(onChanged).toHaveBeenCalledOnce()
    expect(sent).toEqual([expect.objectContaining({
      installation_id: installation, recurrence_timezone: 'Asia/Seoul', recurrence_kind: 'cron',
      action: { kind: 'compose', mode: 'explain', questions: 4, initial_window_hours: 48 },
    })])
    fireEvent.click(view.getByRole('button', { name: '출제 예약하기' }))
    const review = within(view.getByRole('group', { name: '예약할 문제' }))
    expect(review.queryByLabelText('처음 읽을 기간 (시간)')).toBeNull()
    expect(review.getByLabelText<HTMLInputElement>('문제 수').value).toBe('2')
    await act(async () => fireEvent.click(view.getByRole('button', { name: '예약 등록' })))
    expect(sent[1]).toEqual(expect.objectContaining({
      installation_id: installation, action: { kind: 'compose', mode: 'review', questions: 2 },
    }))
    expect(sent).toHaveLength(2)
    expect(send).not.toHaveBeenCalled()
  })

  it('drops unsaved question and schedule settings on account or installation change', async () => {
    const controls = (id: string) => {
      const source = { ...studySource(), configuration: { id, revision: 'v1' } }
      return html`<${StudyControl} study=${studyInstallation(source, id, [])} instance=${source} unavailable=${null}
        send=${vi.fn()} refresh=${vi.fn()} canAdmin onChanged=${vi.fn()} />`
    }
    const view = render(controls('first'))
    for (const change of ['installation', 'account']) {
      await view.findByTestId('addon-schedules-empty')
      fireEvent.click(view.getByRole('button', { name: '한 가지 고르기' }))
      fireEvent.click(view.getByRole('button', { name: '출제 예약하기' }))
      fireEvent.click(view.getByText('고급 설정'))
      fireEvent.input(view.getByLabelText('예약 id'), { target: { value: 'private-draft' } })
      if (change === 'installation') view.rerender(controls('second'))
      else await act(async () => { bumpSessionEpoch() })
      expect(view.queryByTestId('addon-schedule-form')).toBeNull()
      expect(view.getByRole('button', { name: '섞어 풀기', pressed: true })).toBeTruthy()
      expect(sent).toEqual([])
    }
  })

  it('can request a review without reading records while the initial window needs correction', async () => {
    const source = studySource()
    const study = studyInstallation(source, installation, [])
    const send = vi.fn(async (action: Record<string, unknown>) => ({
      kind: 'accepted', requestId: 'retry-misses', receipt: {
        action, state: 'confirmed', instance_id: source.instance_id, incarnation: source.incarnation,
        request_id: 'retry-misses', result: { review: 'empty' },
      },
    } as const))
    const view = render(html`<${StudyControl} study=${study} instance=${source} unavailable=${null} send=${send} refresh=${vi.fn()} canAdmin onChanged=${vi.fn()} />`)
    fireEvent.input(view.getByLabelText('처음 읽을 기간 (시간)'), { target: { value: '-1' } })
    fireEvent.click(view.getByRole('button', { name: '지금 출제' }))
    expect(send).not.toHaveBeenCalled()
    fireEvent.click(view.getByRole('button', { name: '놓친 문제 다시 받기' }))
    await view.findByText('지금 다시 낼 수 있는 문제가 없습니다.')
    expect(send).toHaveBeenCalledExactlyOnceWith({ kind: 'compose', mode: 'review', questions: 3 })
    fireEvent.click(view.getByRole('button', { name: '오답 다시 풀기' }))
    expect(view.queryByRole('button', { name: '지금 출제' })).toBeNull()
    fireEvent.input(view.getByLabelText('문제 수'), { target: { value: '0' } })
    fireEvent.click(view.getByRole('button', { name: '놓친 문제 다시 받기' }))
    expect(send).toHaveBeenCalledTimes(1)
  })

  it.each(['outcome_unknown', 'unconfirmed'])('leaves %s visible without resending or locking a future command', async (state) => {
    const source = studySource()
    const study = studyInstallation(source, installation, [])
    expect(study?.kind).toBe('study')
    const send = vi.fn(async (action: Record<string, unknown>) => {
      if (state === 'unconfirmed') return { kind: 'unconfirmed', requestId: 'lost', reason: 'HTTP 400 · choose fewer questions' } as const
      return { kind: 'accepted', requestId: 'lost', receipt: {
        action, state, instance_id: source.instance_id, incarnation: source.incarnation, request_id: 'lost',
      } } as const
    })
    const view = render(html`<${StudyControl} study=${study} instance=${source} unavailable=${null} send=${send} refresh=${vi.fn()} canAdmin onChanged=${vi.fn()} />`)
    const newRound = within(view.container).getByRole<HTMLButtonElement>('button', { name: '지금 출제' })
    fireEvent.click(newRound)
    const prepare = await view.findByRole('button', { name: /새 회차 준비/ })
    if (state === 'unconfirmed') expect(view.getByText(/HTTP 400 · choose fewer questions/)).toBeDefined()
    expect(newRound.disabled).toBe(true)
    expect(send).toHaveBeenCalledTimes(1)
    fireEvent.click(prepare)
    expect(view.getByText('lost')).toBeTruthy()
    expect(newRound.disabled).toBe(false)
    expect(send).toHaveBeenCalledTimes(1)
  })

  it('polls queued study commands through LaneAddonActionStatusRelayQuery and handles unavailable honestly', async () => {
    const source = studySource()
    const study = studyInstallation(source, installation, [])
    const refresh = vi.fn()
    const statusReads: { readonly instanceId: string; readonly requestId: string }[] = []
    let confirmed = false
    let wrongRequest = true
    let sentAction: Record<string, unknown> = {}
    const baseFetch = globalThis.fetch
    globalThis.fetch = async (input, init) => {
      const vars = laneAddonActionStatusVars(input, init)
      if (vars !== null) {
        statusReads.push(vars)
        return confirmed
          ? Response.json(laneAddonActionStatusRelayData({
              instance_id: source.instance_id,
              incarnation: source.incarnation,
              request_id: 'poll-1',
              state: 'confirmed',
              action: sentAction,
              result: wrongRequest ? { session_id: 'other', request_id: 'poll-2' } : { session_id: 'sess-42' },
              detail: null,
            }))
          : Response.json(laneAddonActionStatusRelayUnavailable('worker offline'))
      }
      if (String(input).startsWith('/api/v1/lane-addons/asks')) return Response.json({ asks: [] })
      return baseFetch(input, init)
    }
    const send = vi.fn(async (action: Record<string, unknown>) => {
      sentAction = action
      return {
        kind: 'accepted',
        requestId: 'poll-1',
        receipt: {
          action, state: 'queued', instance_id: source.instance_id, incarnation: source.incarnation, request_id: 'poll-1',
        },
      } as const
    })
    const view = render(html`<${StudyControl} study=${study} instance=${source} unavailable=${null}
      send=${send} refresh=${refresh} canAdmin onChanged=${vi.fn()} />`)
    fireEvent.click(view.getByRole('button', { name: '지금 출제' }))
    await view.findByRole('button', { name: /새 회차 준비/ })
    expect(statusReads).toEqual([{ instanceId: source.instance_id, requestId: 'poll-1' }])
    confirmed = true
    await act(async () => { fireEvent.click(view.getByRole('button', { name: '요청 확인' })) })
    expect(statusReads).toHaveLength(2)
    expect(refresh).not.toHaveBeenCalled()
    expect(view.queryByText(/회차를 열었습니다/)).toBeNull()
    expect((view.getByRole('button', { name: '지금 출제' }) as HTMLButtonElement).disabled).toBe(true)
    wrongRequest = false
    fireEvent.click(view.getByRole('button', { name: '요청 확인' }))
    await view.findByText('회차를 열었습니다. 문제가 준비되면 어디서든 풀 수 있습니다.')
    expect(statusReads).toHaveLength(3)
    expect(send).toHaveBeenCalledOnce()
    expect(refresh).toHaveBeenCalledOnce()
  })
})
