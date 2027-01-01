// @vitest-environment jsdom
import { observerHeaders } from '../../../fixtures/observer/headers'
import { describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { render, fireEvent, waitFor } from '@testing-library/react'
import { observedValue } from '../../core/resource-cache'
import { observerConnected, startObserverStream } from '../../core/observer'
import { KeeperChatTab } from './keeper-chat-tab'
import { KeeperHeader } from './keeper-header'
import type { KeeperRosterItem, KeeperTurnLane, TurnActivity } from './types'
import { finishObserver, makeRosterKeeper, setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('what a running turn is doing', () => {
  setUpKeeperScreens()

  it('says what a running turn has open in one sentence above the composer, and for how long', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    const send = (preview: object) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name, observation: { owner_key: 'A', preview },
    })}\n\n`))
    const sentence = () => view.container.querySelector('.kp-turn-progress-active')?.textContent?.replace(/\s+/g, ' ').trim()
    const timers = () => [...view.container.querySelectorAll('.kp-turn-progress-active [role="timer"]')].map((timer) => timer.getAttribute('title'))

    send({ revision: 1, status_text: 'rt · tool running: Execute · tool called: Read', activity: 'tool', last_tool: 'Execute',
      updated_at_unix: now, open_activities: [
        { kind: 'tool', tool_use_id: 'b', name: 'Read', stage: 'requested', started_at_unix: now - 2, since_unix: now - 2, cohort: null, reach: null },
        { kind: 'tool', tool_use_id: 'a', name: 'Execute', stage: 'executing', started_at_unix: now - 9, since_unix: now - 8, cohort: null, reach: 'sandbox' },
      ] })
    // The call that runs is named, with how long it has run; the rows below say each call.
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · Execute 외 1건 · 도구 실행 중 · [78]s · Keeper 턴$/))
    expect(timers()).toEqual(['이 상태로 지난 시간'])
    expect([...view.container.querySelectorAll('.kp-open-work-phrase')].map((row) => row.textContent)).toEqual([
      'Read · 도구 호출 준비', 'Execute · 도구 실행 중',
    ])

    // A server from before the list: the activity's word, and no time for a state it did not date.
    send({ revision: 2, status_text: 'rt · tool', activity: 'tool', last_tool: 'Grep', updated_at_unix: now })
    await waitFor(() => expect(sentence()).toBe('작업 중 · 도구 실행 중 · Keeper 턴'))
    expect(timers()).toEqual([])

    // Nothing open between two steps: the activity's word again.
    send({ revision: 3, status_text: 'rt · waiting', activity: 'waiting', last_tool: 'Grep', updated_at_unix: now, open_activities: [] })
    await waitFor(() => expect(sentence()).toBe('작업 중 · 응답 대기 중 · Keeper 턴'))

    send({ revision: 4, status_text: 'rt · receiving reasoning', activity: 'streaming', last_tool: 'Grep', updated_at_unix: now,
      open_activities: [{ kind: 'response', channel: 'thinking', started_at_unix: now - 4, since_unix: now - 3 }] })
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · 추론 중 · [34]s · Keeper 턴$/))

    // An attempt that failed: its list is not what happens now.
    send({ revision: 5, status_text: 'rt · provider attempt failed', activity: 'failed', last_tool: 'Grep', updated_at_unix: now,
      open_activities: [{ kind: 'response', channel: 'thinking', started_at_unix: now - 4, since_unix: now - 3 }] })
    await waitFor(() => expect(sentence()).toBe('시도 실패 · Keeper 턴'))

    // Once the stream is gone the turn is a last observation: what was open stays, how long does not.
    send({ revision: 6, status_text: 'rt · receiving reasoning', activity: 'streaming', last_tool: 'Grep', updated_at_unix: now,
      open_activities: [{ kind: 'response', channel: 'thinking', started_at_unix: now - 4, since_unix: now - 3 }] })
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · 추론 중/))
    await finishObserver(observer, stream)
    await waitFor(() => expect(sentence()).toBe('마지막 확인 · 추론 중 · Keeper 턴'))
    expect(timers()).toEqual([])
  })

  it('names on the turn card only a tool that no open row names', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    const send = (preview: object) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name, observation: { owner_key: 'A', preview: { updated_at_unix: now, ...preview } },
    })}\n\n`))
    const call = (name: string, stage: 'requested' | 'executing') => ({
      kind: 'tool', tool_use_id: name, name, stage, started_at_unix: now - 3, since_unix: now - 2, cohort: null, reach: null,
    })
    const toolPills = () => [...view.container.querySelectorAll('[data-testid="chat-live-turn-card"] .kp-hierarchy-rail .kp-pill')]
      .map((pill) => pill.textContent)
    const rows = () => [...view.container.querySelectorAll('[data-testid="chat-live-turn-card"] .kp-open-work-phrase')]
      .map((row) => row.textContent)

    // The last tool observed is a call the model has only started: its row says so, and no pill says that it runs.
    send({ revision: 1, status_text: 'rt · tool called: Read', activity: 'tool', last_tool: 'Read', open_activities: [call('Read', 'requested')] })
    await waitFor(() => expect(rows()).toEqual(['Read · 도구 호출 준비']))
    expect(toolPills()).toEqual([])

    // The last tool observed has returned while another call runs: it is the last tool, not the one that runs.
    send({ revision: 2, status_text: 'rt · tool running: Execute', activity: 'tool', last_tool: 'Grep', open_activities: [call('Execute', 'executing')] })
    await waitFor(() => expect(toolPills()).toEqual(['최근 도구 · Grep']))
    expect(rows()).toEqual(['Execute · 도구 실행 중'])

    // Nothing is open and no streaming tail or failure: live card stays hidden while composer bar shows status.
    send({ revision: 3, status_text: 'rt · waiting', activity: 'waiting', last_tool: 'Grep', open_activities: [] })
    await waitFor(() => expect(view.queryByTestId('chat-live-turn-card')).toBeNull())
    expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('응답 대기 중')

    // A server from before the list with a streaming tail still shows the tool pill on the card.
    send({ revision: 4, status_text: 'rt · tool', activity: 'tool', last_tool: 'Grep', text_tail: 'searching' })
    await waitFor(() => expect(toolPills()).toEqual(['도구 실행 중 · Grep']))

    await finishObserver(observer, stream)
  })

  it("says the turn on its card in the dashboard's words once the open work is listed", async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    let revision = 0
    const send = (preview: object) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name,
      observation: { owner_key: 'A', preview: { revision: ++revision, updated_at_unix: now, last_tool: null, ...preview } },
    })}\n\n`))
    const call = (name: string) => ({
      kind: 'tool', tool_use_id: name, name, stage: 'executing', started_at_unix: now - 3, since_unix: now - 2, cohort: null, reach: null,
    })
    const card = () => view.container.querySelector('[data-testid="chat-live-turn-card"]')
    const texts = (selector: string) => [...(card()?.querySelectorAll(selector) ?? [])].map((line) => line.textContent?.trim())
    // The card's lines, top to bottom: `rows` stands for the list of open work.
    const lines = () => [...(card()?.querySelectorAll('.kp-live-turn-status, .kp-open-work') ?? [])]
      .map((line) => line.matches('.kp-open-work') ? 'rows' : line.textContent?.trim())
    const tone = (testId: string) => card()?.querySelector(`[data-testid="${testId}"]`)?.getAttribute('data-tone') ?? null
    const laneTitle = () => card()?.querySelector('.kp-pill[data-tone="brass"]')?.getAttribute('title') ?? null

    // The rows say what runs: the server's sentence is not drawn beside them, and stays behind the lane's name.
    send({ status_text: 'rt-1 · tool running: Execute', activity: 'tool', open_activities: [call('Execute')] })
    await waitFor(() => expect(texts('.kp-open-work-phrase')).toEqual(['Execute · 도구 실행 중']))
    expect(lines()).toEqual(['rows'])
    expect(laneTitle()).toBe('rt-1 · tool running: Execute')

    // Nothing is open and no text_tail/failure: card hides, composer progress line carries the status.
    send({ status_text: 'rt-1 · waiting for model', activity: 'waiting', open_activities: [] })
    await waitFor(() => expect(card()).toBeNull())
    expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('응답 대기 중')

    // A preparation step is said above the call the list still holds.
    send({
      status_text: 'rt-1 · preparing', activity: 'preparing', open_activities: [call('Execute')],
      preparation: { phase: 'context', turn_ref: null, started_at_unix: now - 4, state: 'active', finished_at_unix: null, elapsed_ns: null },
    })
    await waitFor(() => expect(lines()).toEqual(['준비 중 · 컨텍스트', 'rows']))

    // The attempt failed: one line says so and why, in the tone of a turn that stopped short.
    send({ status_text: 'rt-1 · attempt failed · last failure: 429 from provider', activity: 'failed', open_activities: [], last_failure: '429 from provider' })
    await waitFor(() => expect(lines()).toEqual(['시도 실패 · 429 from provider']))
    expect(tone('chat-turn-failure')).toBe('bad')

    // A failed attempt whose reason the server did not send still reports failure in the composer bar.
    send({ status_text: 'rt-1 · attempt failed', activity: 'failed', open_activities: [] })
    await waitFor(() => expect(card()).toBeNull())
    expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('시도 실패')

    // A server from before the list omits open_activities; the composer bar still says what runs.
    send({ status_text: 'rt-2 · tool running: Execute · last failure: 429 from provider', activity: 'tool', last_failure: '429 from provider' })
    await waitFor(() => expect(view.container.querySelector('.kp-turn-progress-active')?.textContent).toContain('도구 실행 중'))

    await finishObserver(observer, stream)
  })

  it('says which preparation step a turn is in, and that a step which did not finish stopped', async () => {
    const keeper = makeRosterKeeper()
    let observer!: ReadableStreamDefaultController<Uint8Array>
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') {
        return new Response(new ReadableStream({ start: (controller) => { observer = controller } }),
          { headers: observerHeaders })
      }
      return Response.json({ operations: [], messages: [], rows: [], keepers: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const read = observedValue(new Map(), Date.now() - 1000)
    const view = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} turnSnapshot=${read} />`)
    const now = Date.now() / 1000
    let revision = 0
    const send = (preparation: object | null | undefined, startup?: object) => observer.enqueue(new TextEncoder().encode(`data: ${JSON.stringify({
      type: 'keeper_turn_preview_changed', name: keeper.name,
      observation: { owner_key: 'A', preview: {
        revision: ++revision, status_text: 'rt · preparing', activity: 'preparing', last_tool: null, updated_at_unix: now,
        open_activities: [], preparation, startup_preparation: startup,
      } },
    })}\n\n`))
    const progress = () => view.container.querySelector('.kp-turn-progress-active')
    const sentence = () => progress()?.textContent?.replace(/\s+/g, ' ').trim()
    const step = { phase: 'workspace_memory', turn_ref: null, started_at_unix: now - 4, state: 'active', finished_at_unix: null, elapsed_ns: null }

    const wait = { ...step, phase: 'addon_start_wait' }
    send(null, wait)
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · Add-on 시작 대기 중 · [45]s · Keeper 턴$/))
    send(null, { ...wait, state: 'prepared', finished_at_unix: now - 1, elapsed_ns: '3000000000' })
    await waitFor(() => expect(sentence()).toBe('작업 중 · Add-on 대기 종료 · Keeper 턴'))
    send(null, { ...wait, state: 'cancelled', finished_at_unix: now, elapsed_ns: '4000000000' })
    await waitFor(() => expect(sentence()).toBe('Add-on 대기 취소 · Keeper 턴'))
    expect(progress()?.getAttribute('data-tone')).toBe('bad')

    send(step)
    await waitFor(() => expect(sentence()).toMatch(/^작업 중 · 준비 중 · 공유 기억 · [45]s · Keeper 턴$/))
    expect(progress()?.getAttribute('data-tone')).toBe('info')

    // The step is done and the server has seen nothing after it yet: no time runs.
    send({ ...step, state: 'prepared', finished_at_unix: now - 1, elapsed_ns: '3000000000' })
    await waitFor(() => expect(sentence()).toBe('작업 중 · 공유 기억 준비 완료 · Keeper 턴'))

    // A step that did not finish: the turn is not said to be working.
    send({ ...step, phase: 'tools', state: 'raised', finished_at_unix: now, elapsed_ns: '4000000000' })
    await waitFor(() => expect(sentence()).toBe('도구 준비 중 예외 · Keeper 턴'))
    expect(progress()?.getAttribute('data-tone')).toBe('bad')
    expect(view.container.querySelector('.kp-turn-progress-active .kp-live-dot')).toBeNull()

    // A server from before the field, or a step this dashboard cannot read: the activity's word.
    send(undefined)
    await waitFor(() => expect(sentence()).toBe('작업 중 · 준비 중 · Keeper 턴'))
    expect(progress()?.getAttribute('data-tone')).toBe('info')

    await finishObserver(observer, stream)
  })

  it('says in the header which turn is open and what it is doing, in the words the Chat tab uses', () => {
    const header = (active_turn: KeeperRosterItem['active_turn']) => {
      const view = render(
        html`<${KeeperHeader} keeper=${makeRosterKeeper({ active_turn })} activeTab="memory" onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`,
      )
      const pill = view.container.querySelector('[data-turn-pill]')
      const seen = pill
        ? { says: pill.textContent?.trim(), tone: pill.getAttribute('data-tone'), title: pill.getAttribute('title') }
        : null
      view.unmount()
      return seen
    }
    const turn = (lane: KeeperTurnLane, preview: Partial<NonNullable<NonNullable<KeeperRosterItem['active_turn']>['preview']>> | null) => ({
      lane, started_at_unix: 10,
      preview: preview && {
        status_text: 'rt-1 · said by the server', activity: 'tool' as TurnActivity, preparation: null, work_context: null, open_activities: null,
        text_tail: 'the tail of the reply',
        last_tool: 'Grep', last_failure: null, runtime_id: null, updated_at_unix: 20, revision: 1, ...preview,
      },
    })
    const tool = (name: string, stage: 'executing' | 'requested') => ({
      kind: 'tool' as const, tool_use_id: null, name, stage, started_at_unix: 11, since_unix: 12, cohort: null, reach: null,
    })

    expect(header(null)).toBeNull()
    // The open work, with the server's sentence behind it and none of the reply's text.
    expect(header(turn('autonomous', { open_activities: [tool('Read', 'requested'), tool('Execute', 'executing')] }))).toEqual({
      says: '● 자율 턴 · Execute 외 1건 · 도구 실행 중', tone: 'brass', title: 'rt-1 · said by the server',
    })
    // A server that sends no list: the activity's word, and no guess from the last tool.
    expect(header(turn('chat_operation', {}))?.says).toBe('● 대화 턴 · 도구 실행 중')
    expect(header(turn('maintenance', { activity: 'preparing' }))?.says).toBe('● 유지보수 턴 · 준비 중')
    // The pill is the color of an open turn whatever the turn is doing: the words say the rest.
    expect(header(turn('autonomous', { activity: 'failed', open_activities: [] }))).toMatchObject({ says: '● 자율 턴 · 시도 실패', tone: 'brass' })
    expect(header(turn('autonomous', {
      activity: 'preparing', open_activities: [], preparation: { state: 'active', phase: 'workspace_memory', started_at_unix: 15 },
    }))).toMatchObject({ says: '● 자율 턴 · 준비 중 · 공유 기억', tone: 'brass' })
    expect(header(turn('autonomous', {
      activity: 'preparing', open_activities: [], preparation: { state: 'cancelled', phase: 'context', started_at_unix: 15 },
    }))).toMatchObject({ says: '● 자율 턴 · 컨텍스트 준비 취소', tone: 'brass' })
    // A turn with no preview yet says only that it is open.
    expect(header(turn('autonomous', null))).toEqual({ says: '● 자율 턴', tone: 'brass', title: null })
  })

  it('uses an observed turn in place of idle health while keeping pause and fault visible', () => {
    const activeTurn: KeeperRosterItem['active_turn'] = { lane: 'chat_operation', started_at_unix: 10, preview: null }
    const header = (active_turn: KeeperRosterItem['active_turn'], options: Partial<KeeperRosterItem> = {}) =>
      html`<${KeeperHeader}
        keeper=${makeRosterKeeper({ health: 'idle', active_turn, ...options })}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`
    const view = render(header(null))
    expect(view.getByText('첫 턴 전', { exact: true })).toBeTruthy()

    view.rerender(header(activeTurn))
    expect(view.queryByText('첫 턴 전', { exact: true })).toBeNull()
    expect(view.getByText('● 대화 턴', { exact: true })).toBeTruthy()

    view.rerender(header(activeTurn, { paused: true }))
    expect(view.getByText('일시정지', { exact: true })).toBeTruthy()

    view.rerender(header(activeTurn, {
      attention: { state: 'blocked', summary: 'Provider configuration is missing' },
      runtime_blocker_summary: 'Provider configuration is missing',
    }))
    expect(view.getByText('⚠ 막힘', { exact: true })).toBeTruthy()
    fireEvent.click(view.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))
    expect(view.getByRole('region', { name: 'Keeper 런타임 진단' }).textContent)
      .toContain('Provider configuration is missing')
    fireEvent.click(view.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))

    view.rerender(header(null))
    expect(view.getByText('첫 턴 전', { exact: true })).toBeTruthy()
  })
})
