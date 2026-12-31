// @vitest-environment jsdom
import { graphqlOperation } from '../../test-support/graphql-request'
import { describe, expect, it, vi } from 'vitest'
import {
  isKeeperSandboxGqlUrl,
  keeperSandboxFoundGqlBody,
  keeperSandboxNotFoundGqlBody,
} from '../../test-support/sandboxes-graphql'
import { html } from '../../lib/html'
import { act, render, fireEvent, waitFor } from '@testing-library/react'
import * as observer from '../../core/observer'
import { authSession } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { toolCallsRead, toolCallsReply } from '../../test-support/tool-calls-graphql'
import { shellToasts } from '../../shell/shell-state'
import { decodeKeeperLinkedTasks } from './keeper-linked-tasks-api'
import { decodeToolApprovalModes } from './keeper-tool-approval-modes'
import { KeeperNextTurnWords } from './keeper-next-turn-words'
import { KeeperWorkSandboxTab } from './keeper-work-sandbox-tab'
import { setUpKeeperScreens } from './keeper-screens.test-fixture'

describe('the Work tab', () => {
  setUpKeeperScreens()

  const saved = { text: 'draft', created_at: 5, created_by: 'dana', consumed_at: null, consumed_turn: null }
  const confirmation = { ok: true, keeper: 'alpha', pending: true, note: saved }

  it.each([
    { ...confirmation, ok: false },
    { ...confirmation, keeper: 'other' },
    { ...confirmation, note: { ...saved, text: 'different' } },
    { ...confirmation, note: { ...saved, created_by: '' } },
    { ...confirmation, note: { ...saved, created_at: null } },
    { ...confirmation, note: { ...saved, consumed_turn: 1 } },
    { ...confirmation, note: { ...saved, consumed_at: 8, consumed_turn: 1 } },
    { ...confirmation, pending: false, note: { ...saved, consumed_at: 8, consumed_turn: 1 } },
    { keeper: 'alpha', pending: true, note: saved },
  ])('preserves edits when the note write cannot be confirmed (%j)', async (reply) => {
    let posts = 0
    vi.stubGlobal('fetch', async (_input: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        posts++
        return Response.json(reply)
      }
      return Response.json({ keeper: 'alpha', pending: true, note: { ...saved, text: posts ? 'server now' : 'older' } })
    })
    const view = render(html`<${KeeperNextTurnWords} keeperName="alpha" ownership=${{ kind: 'operator' }} />`)
    const area = view.getByLabelText('다음 턴에 전할 말 입력') as HTMLTextAreaElement
    await waitFor(() => expect(area.value).toBe('older'))
    fireEvent.input(area, { target: { value: 'draft' } })
    fireEvent.click(view.getByRole('button', { name: '다음 턴에 전하기' }))
    await view.findByRole('alert')
    await view.findByText('server now')
    expect(area.value).toBe('draft')
    expect(posts).toBe(1)
    expect(shellToasts.peek().some((toast) => toast.tone === 'success')).toBe(false)
  })

  it.each([true, false])('reconciles a pending note without attributing a lost write or losing later edits (edited=%s)', async (edited) => {
    let resolve!: (value: Response) => void
    const read = new Promise<Response>((done) => { resolve = done })
    const fetcher = vi.fn()
      .mockResolvedValueOnce(Response.json({ ...confirmation, note: { ...saved, text: 'old' } }))
      .mockResolvedValueOnce(Response.json({}))
      .mockReturnValueOnce(read)
    vi.stubGlobal('fetch', fetcher)
    const view = render(html`<${KeeperNextTurnWords} keeperName="alpha" ownership=${{ kind: 'operator' }} />`)
    const area = await view.findByDisplayValue('old') as HTMLTextAreaElement
    fireEvent.input(area, { target: { value: 'draft' } })
    fireEvent.click(view.getByRole('button', { name: '다음 턴에 전하기' }))
    await view.findByRole('alert')
    if (edited) fireEvent.input(area, { target: { value: 'new words' } })
    await act(async () => resolve(Response.json(confirmation)))
    await waitFor(() => expect(view.queryByRole('alert')).toBeNull())
    expect(area.value).toBe(edited ? 'new words' : 'draft')
    expect(Boolean(view.queryByText('저장되지 않은 초안'))).toBe(edited)
    expect((view.getByRole('button') as HTMLButtonElement).disabled).toBe(!edited)
    expect(fetcher).toHaveBeenCalledTimes(3)
    expect(shellToasts.peek().some((toast) => toast.tone === 'success')).toBe(false)
  })

  it('ignores an earlier turn read that finishes after a confirmed save, even at the same timestamp', async () => {
    let emit!: observer.ObserverListener
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(fn => { emit = fn; return () => {} })
    let resolve!: (value: Response) => void
    const read = new Promise<Response>((done) => { resolve = done })
    const older = { ...confirmation, note: { ...saved, text: 'old' } }
    const fetcher = vi.fn().mockResolvedValueOnce(Response.json(older))
      .mockReturnValueOnce(read).mockResolvedValueOnce(Response.json(confirmation))
    vi.stubGlobal('fetch', fetcher)
    const view = render(html`<${KeeperNextTurnWords} keeperName="alpha" ownership=${{ kind: 'operator' }} />`)
    const area = await view.findByDisplayValue('old') as HTMLTextAreaElement
    act(() => emit(observer.observerFrame('message', JSON.stringify({ type: 'keeper_turn_changed', name: 'alpha' }))))
    await waitFor(() => expect(fetcher).toHaveBeenCalledTimes(2))
    expect(view.queryByText(/마지막 조회 표시 중/)).toBeNull()
    fireEvent.input(area, { target: { value: 'draft' } })
    fireEvent.click(view.getByRole('button', { name: '다음 턴에 전하기' }))
    await waitFor(() => expect(shellToasts.peek().some((toast) => toast.tone === 'success')).toBe(true))
    await act(async () => resolve(Response.json(older)))
    expect(area.value).toBe('draft')
    expect(view.queryByText('저장되지 않은 초안')).toBeNull()
    expect(fetcher).toHaveBeenCalledTimes(3)
  })

  it('lists the task, sandbox and tool calls of a Keeper and sends a note for its next turn', async () => {
    let savedNoteBody: Record<string, unknown> | null = null
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      const json = (data: unknown) =>
        new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        return json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 1, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [{
                id: 'Task:t-1',
                taskId: 't-1',
                title: 'Audit sandbox',
                priority: 1,
                goalId: 'g-1',
                lastTransitionAt: '2026-12-15T00:00:00Z',
                lifecycle: { __typename: 'TaskInProgress', assigneeName: 'code-reviewer-sister' },
              }],
            },
          },
        })
      }
      const calls = toolCallsRead(url)
      if (calls) return toolCallsReply(calls, { calls: [{ tool: 'rg', durationMs: 18, input: {}, output: '{}' }] })
      if (url.includes('/tool-stats')) {
        return json({ keeper: 'code-reviewer-sister', window_hours: 24, total_entries: 1, tools: [{ name: 'rg', call_count: 1, success_count: 1, failure_count: 0, avg_duration_ms: 18, p95_duration_ms: 18 }] })
      }
      if (url.includes('/operator-note')) {
        if (init?.method === 'POST') {
          savedNoteBody = JSON.parse(String(init.body ?? '{}')) as Record<string, unknown>
          return json({ ok: true, keeper: 'code-reviewer-sister', pending: true, note: { text: savedNoteBody.text, created_by: 'op', created_at: 200, consumed_at: null, consumed_turn: null } })
        }
        return json({ keeper: 'code-reviewer-sister', pending: false, note: { text: 'Initial note', created_by: 'op', created_at: 100, consumed_at: 105, consumed_turn: 5 } })
      }
      if (isKeeperSandboxGqlUrl(url, 'code-reviewer-sister')) {
        return json(keeperSandboxFoundGqlBody({ keeper: 'code-reviewer-sister', backend: 'microvm' }))
      }
      return json({ entries: [], turns: [] })
    })

    const ws = render(html`<${KeeperWorkSandboxTab} keeperName="code-reviewer-sister" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await waitFor(() => {
      expect(ws.container.textContent).toContain('Audit sandbox')
      expect(ws.container.textContent).toContain('microvm')
      expect(ws.getByRole('region', { name: /이 Keeper의 도구 호출/ }).textContent).toContain('0건')
      expect(ws.container.textContent).toContain('rg')
    })

    const noteArea = ws.getByLabelText('다음 턴에 전할 말 입력') as HTMLTextAreaElement
    fireEvent.input(noteArea, { target: { value: 'Prioritize tests next turn' } })
    fireEvent.click(ws.getByRole('button', { name: '다음 턴에 전하기' }))
    await waitFor(() => {
      expect(savedNoteBody).toEqual({ text: 'Prioritize tests next turn' })
    })
  })

  it('shows a received Keeper task while other reads are pending and preserves edits across note reads and writes', async () => {
    const keeper = 'code-reviewer-sister'
    const json = (data: unknown, status = 200) =>
      new Response(JSON.stringify(data), {
        status, headers: { 'Content-Type': 'application/json', 'x-masc-sse-instance-id': 'sandbox' },
      })
    let resolveSandbox!: (response: Response) => void
    let resolveNote!: (response: Response) => void
    let resolveSave!: (response: Response) => void
    const firstSandbox = new Promise<Response>(resolve => { resolveSandbox = resolve })
    const noteRead = new Promise<Response>(resolve => { resolveNote = resolve })
    const noteWrite = new Promise<Response>(resolve => { resolveSave = resolve })
    let sandboxReads = 0
    const saves: unknown[] = []
    const mockFetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        return json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 0, claimed: 0, inProgress: 1, awaitingVerification: 0, done: 0, cancelled: 0 },
              currentTasks: [{
                id: 'Task:t-1',
                taskId: 't-1',
                title: 'Inspect local cache',
                priority: 1,
                goalId: null,
                lastTransitionAt: '2026-12-15T00:00:00Z',
                lifecycle: { __typename: 'TaskInProgress', assigneeName: keeper },
              }],
            },
          },
        })
      }
      if (isKeeperSandboxGqlUrl(url, keeper)) {
        if (++sandboxReads === 1) return firstSandbox
        if (sandboxReads === 2) {
          return json({
            data: { keeperSandbox: { __typename: 'KeeperSandboxUnavailable', message: 'Route unavailable' } },
          })
        }
        if (sandboxReads === 3) return json(keeperSandboxNotFoundGqlBody('No sandbox telemetry'))
        return json(keeperSandboxFoundGqlBody({ keeper, backend: 'microvm' }))
      }
      if (url.endsWith('/operator-note')) {
        if (init?.method === 'POST') {
          saves.push(JSON.parse(String(init.body)))
          return noteWrite
        }
        return noteRead
      }
      if (url.endsWith('/forks?view=recent')) {
        return json({
          schema: 'masc.keeper-forks.dashboard.v2', keeper, view: 'recent',
          journal: 'absent',
          outstanding: { total: 0, awaiting_snapshot: 0, waiting: 0, occupied: 0, awaiting_handoff: 0, held_destinations: 0 },
          sampled_at: 1, first_waiting_at: null, turn_log: 'not_needed', rows: [], next_before: null,
        })
      }
      const calls = toolCallsRead(input, init)
      return calls ? toolCallsReply(calls) : json({ tools: [] })
    })
    vi.stubGlobal('fetch', mockFetch)
    const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await view.findByText('Inspect local cache')
    expect(view.getByRole('region', { name: 'Keeper 샌드박스 상태' }).textContent).toContain('샌드박스 불러오는 중')
    expect(view.queryByText('현재 조회에서 샌드박스 텔레메트리 행을 찾지 못했습니다.')).toBeNull()

    const note = view.getByLabelText('다음 턴에 전할 말 입력') as HTMLTextAreaElement
    fireEvent.input(note, { target: { value: 'Temporary draft' } })
    fireEvent.input(note, { target: { value: '' } })
    await act(async () => {
      resolveNote(json({ keeper, pending: false, note: { text: 'Old saved note', created_by: 'op', created_at: 100, consumed_at: 110, consumed_turn: 5 } }))
      resolveSandbox(json({ error: 'Sandbox unavailable' }, 503))
    })
    expect((await view.findByTestId('keeper-words-delivered')).textContent).toContain('Old saved note')
    expect(note.value).toBe('')
    await view.findByRole('alert')
    fireEvent.click(view.getByRole('button', { name: '샌드박스 다시 불러오기' }))
    await view.findByText(/Route unavailable/)
    expect(view.queryByText('현재 조회에서 샌드박스 텔레메트리 행을 찾지 못했습니다.')).toBeNull()
    fireEvent.click(view.getByRole('button', { name: '샌드박스 다시 불러오기' }))
    await view.findByText('현재 조회에서 샌드박스 텔레메트리 행을 찾지 못했습니다.')
    fireEvent.click(view.getByRole('button', { name: '샌드박스 다시 불러오기' }))
    await view.findByText('microvm')
    expect(sandboxReads).toBe(4)
    expect(mockFetch.mock.calls.filter(([url]) => graphqlOperation(String(url)) === 'KeeperLinkedTasksApiQuery')).toHaveLength(1)

    fireEvent.input(note, { target: { value: 'Save this draft' } })
    fireEvent.click(view.getByRole('button', { name: '다음 턴에 전하기' }))
    expect((view.getByRole('button', { name: '저장 중…' }) as HTMLButtonElement).disabled).toBe(true)
    fireEvent.input(note, { target: { value: 'Keep editing during the save' } })
    await act(async () => {
      resolveSave(json({ ok: true, keeper, pending: true, note: { text: 'Save this draft', created_by: 'op', created_at: 120, consumed_at: null, consumed_turn: null } }))
    })
    await waitFor(() =>
      expect(shellToasts.value.some((t) => t.tone === 'success' && t.message === '다음 턴에 전할 말을 저장했습니다.')).toBe(true),
    )
    expect(saves).toEqual([{ text: 'Save this draft' }])
    expect(note.value).toBe('Keep editing during the save')
    expect(view.getByText('저장되지 않은 초안')).toBeTruthy()
  })

  it.each([
    { partial: true, matching: true },
    { partial: true, matching: false },
    { partial: false, matching: true },
    { partial: false, matching: false },
  ])('qualifies Keeper matches in the workspace backlog sample (partial=$partial, match=$matching)', async ({ partial, matching }) => {
    const keeper = 'hermes'
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: {
                todo: 0,
                claimed: 1,
                inProgress: 0,
                awaitingVerification: 0,
                done: partial ? 24 : 0,
                cancelled: 0,
              },
              currentTasks: [{
                id: 'Task:t-sample',
                taskId: 't-sample',
                title: 'Retained review',
                priority: 1,
                goalId: null,
                lastTransitionAt: '2026-12-15T00:00:00Z',
                lifecycle: { __typename: 'TaskClaimed', assigneeName: matching ? keeper : 'other' },
              }],
            },
          },
        })
      }
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const region = view.getByRole('region', { name: '연결된 작업' })
    await waitFor(() =>
      expect(region.textContent).toContain(
        partial
          ? '작업 공간 전체 25건 중 1건 조회'
          : (matching ? 'Retained review' : '조회된 담당 작업 없음'),
      ),
    )
    expect(region.textContent?.includes('작업 공간 전체 25건 중 1건 조회')).toBe(partial)
    expect(region.textContent).not.toContain('Linked Tasks (25)')
    if (matching) {
      expect(view.getByText('Retained review')).toBeTruthy()
    } else if (partial) {
      expect(region.textContent).not.toContain('연결된 Task (0)')
      expect(region.textContent).not.toContain('조회된 담당 작업 없음')
      expect(region.textContent).toContain('이 조회 결과에서 담당 작업을 찾지 못했습니다.')
    } else {
      expect(region.textContent).toContain('연결된 Task (0)')
      expect(region.textContent).toContain('조회된 담당 작업 없음')
    }
    view.unmount()
  })

  it('filters KeeperLinkedTasksApiQuery across all TaskLifecycle variants and surfaces TasksBacklogUnavailable', async () => {
    const keeper = 'hermes'
    let unavailable = false
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (graphqlOperation(url, init) === 'KeeperLinkedTasksApiQuery') {
        if (unavailable) {
          return Response.json({
            data: { tasks: { __typename: 'TasksBacklogUnavailable', detail: 'backlog store unreadable' } },
          })
        }
        return Response.json({
          data: {
            tasks: {
              __typename: 'TasksSnapshot',
              backlog: { todo: 1, claimed: 1, inProgress: 0, awaitingVerification: 1, done: 1, cancelled: 1 },
              currentTasks: [
                { id: 'Task:t-todo', taskId: 't-todo', title: 'Unassigned todo', priority: 1, goalId: null, lastTransitionAt: '2026-12-15T00:00:00Z', lifecycle: { __typename: 'TaskTodo', todo: true } },
                { id: 'Task:t-claimed', taskId: 't-claimed', title: 'Claimed by hermes', priority: 1, goalId: 'g-1', lastTransitionAt: '2026-12-15T00:01:00Z', lifecycle: { __typename: 'TaskClaimed', assigneeName: keeper } },
                { id: 'Task:t-await', taskId: 't-await', title: 'Awaiting proof', priority: 2, goalId: null, lastTransitionAt: '2026-12-15T00:02:00Z', lifecycle: { __typename: 'TaskAwaitingVerification', assigneeName: keeper } },
                { id: 'Task:t-done', taskId: 't-done', title: 'Done by other', priority: 1, goalId: null, lastTransitionAt: '2026-12-15T00:03:00Z', lifecycle: { __typename: 'TaskDone', assigneeName: 'other' } },
                { id: 'Task:t-cancel', taskId: 't-cancel', title: 'Cancelled task', priority: 1, goalId: null, lastTransitionAt: '2026-12-15T00:04:00Z', lifecycle: { __typename: 'TaskCancelled', cancelledBy: keeper } },
              ],
            },
          },
        })
      }
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const region = view.getByRole('region', { name: '연결된 작업' })
    await waitFor(() => expect(region.textContent).toContain('Claimed by hermes'))
    expect(region.textContent).toContain('연결된 Task (2)')
    expect(region.textContent).toContain('Awaiting proof')
    expect(region.textContent).not.toContain('Unassigned todo')
    expect(region.textContent).not.toContain('Done by other')
    expect(region.textContent).not.toContain('Cancelled task')
    view.unmount()

    unavailable = true
    const errView = render(html`<${KeeperWorkSandboxTab} keeperName=${keeper} ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const errRegion = errView.getByRole('region', { name: '연결된 작업' })
    await waitFor(() => expect(errRegion.textContent).toContain('backlog store unreadable'))
    errView.unmount()
  })

  it.each([true, false])('shows tool coverage gaps with only observed rows (rows=%s)', async withRows => {
    const gap = { stale_reason: 'trajectory append failed' }
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/tool-stats')) return Response.json({
        health: 'coverage_gap', stale_reason: gap.stale_reason, coverage_gaps: [gap],
        total_entries: Number(withRows), tools: withRows ? [{ name: 'retained-stat', call_count: 1 }] : [],
        projection_diagnostics: { cache_state: 'stale', stale_reason: 'cached observation' },
      })
      const read = toolCallsRead(input)
      if (read) return toolCallsReply(read, {
        health: 'coverage_gap', staleReason: 'IO row was dropped', calls: withRows ? [{ ts: 1, tool: 'retained-call' }] : [],
      })
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName="hermes" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const stats = view.getByRole('region', { name: '도구 호출 통계' })
    const calls = view.getByRole('region', { name: '도구 호출 내역' })
    await waitFor(() => expect(stats.textContent).toContain(gap.stale_reason))
    expect(stats.textContent).toContain('cached observation')
    expect(calls.textContent).toContain('IO row was dropped')
    if (withRows) {
      expect(stats.textContent).toContain('retained-stat')
      expect(calls.textContent).toContain('retained-call')
    } else {
      expect(stats.textContent).not.toContain('0 calls')
      expect(stats.textContent).not.toContain('24시간 동안 부른 도구가 없습니다')
      expect(calls.textContent).not.toContain('Tool Calls (0)')
      expect(calls.textContent).not.toContain('도구 호출 기록 없음')
    }
  })

  it('separates unreported fields, measured zero, pending receipts and calls with unknown outcomes', async () => {
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      if (String(input).includes('/tool-stats')) return Response.json({
        keeper: 'hermes', health: 'ok', total_entries: 5,
        tools: [
          { name: 'send', call_count: 4, success_count: 1, failure_count: 1, deferred_count: 1, unknown_count: 1, p95_duration_ms: 0 },
          { name: 'read', call_count: 1, failure_count: 0 },
        ],
      })
      const calls = toolCallsRead(input)
      return calls ? toolCallsReply(calls, { health: 'empty' }) : Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName="hermes" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const stats = view.getByRole('region', { name: '도구 호출 통계' })
    await waitFor(() => expect(stats.textContent).toContain('성공 1 · 보류 1 · 실패 1 · 미확정 1'))
    expect(stats.textContent).toContain('성공 — · 보류 — · 실패 0 · 미확정 —')
    expect(stats.textContent).toContain('기간 미확인')
    expect(stats.textContent).toContain('p95 0ms')
    expect(stats.textContent).toContain('p95 미측정')
  })

  it('distinguishes a retained empty stats projection from a fresh empty calls source', async () => {
    const empty = { health: 'empty', stale_reason: 'no_entries', coverage_gaps: [] }
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/tool-stats')) return Response.json({
        ...empty, total_entries: 0, tools: [], projection_diagnostics: { cache_state: 'stale', stale_reason: 'refresh interrupted' },
      })
      const calls = toolCallsRead(input)
      if (calls) return toolCallsReply(calls, { health: 'empty', staleReason: 'no_entries' })
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName="hermes" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await view.findByText('도구 호출 기록 없음')
    const stats = view.getByRole('region', { name: '도구 호출 통계' })
    expect(stats.textContent).toContain('refresh interrupted')
    expect(stats.textContent).not.toContain('0 calls')
    expect(stats.textContent).not.toContain('24시간 동안 부른 도구가 없습니다')
  })

  it('does not turn recovered tool coverage gaps into a current failure', async () => {
    const history = { health: 'ok', stale_reason: null, coverage_gaps: [{ stale_reason: 'recovered append error' }] }
    vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.includes('/tool-stats')) return Response.json({ ...history, window_hours: 24, total_entries: 1, tools: [{ name: 'rg', call_count: 1 }] })
      const calls = toolCallsRead(input)
      if (calls) return toolCallsReply(calls, { calls: [{ ts: 1, tool: 'rg' }] })
      return Response.json({}, { status: 404 })
    })
    const view = render(html`<${KeeperWorkSandboxTab} keeperName="hermes" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await view.findByRole('heading', { name: '도구 호출 내역 (1)' })
    expect(view.getByRole('heading', { name: '도구 호출 통계 (24시간 · 1회)' })).toBeTruthy()
    expect(view.container.textContent).not.toContain('recovered append error')
  })

  it('wires KeeperWorkSandboxTab sandbox config shortcut with URL encoding and hides admin-only links for multi-account workers', async () => {
    const json = (data: unknown) =>
      new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isKeeperSandboxGqlUrl(url, 'wkbl/front')) {
        return json(keeperSandboxFoundGqlBody({ keeper: 'wkbl/front', backend: 'ssh_unbound' }))
      }
      return json({ tasks: [], entries: [], tools: [] })
    }))

    const navCalls: string[] = []
    authSession.value = makeSignedInSession({ role: 'admin' })
    const adminView = render(html`<${KeeperWorkSandboxTab} keeperName="wkbl/front" ownership=${{ kind: 'operator' }} onNavigate=${(p: string) => navCalls.push(p)} onInspect=${vi.fn()} />`)
    const cfgBtn = adminView.getByTestId('keeper-sandbox-config-btn') as HTMLButtonElement
    fireEvent.click(cfgBtn)
    expect(navCalls).toEqual(['/keepers/wkbl%2Ffront/config?section=sandbox'])
    adminView.unmount()

    // Non-admin worker MUST NOT see admin-only sandbox config / Infra buttons
    authSession.value = makeSignedInSession({ accountId: 'u-w', role: 'worker' })
    const workerView = render(html`<${KeeperWorkSandboxTab} keeperName="wkbl/front" ownership=${{ kind: 'operator' }} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    expect(workerView.queryByTestId('keeper-sandbox-config-btn')).toBeNull()
    expect(workerView.queryByTestId('keeper-sandbox-infra-btn')).toBeNull()
    workerView.unmount()
  })

  it('fails closed in Relay decoders for tool approval modes, tool stats, and linked tasks on unknown enums, unions, or keeper mismatch', () => {
    // 1. decodeToolApprovalModes
    expect(decodeToolApprovalModes({
      defaultMode: 'AUTO',
      overrides: [{ keeper: 'luna', mode: 'YOLO' }],
      restoreError: null,
    })).toEqual({
      ok: true,
      value: { defaultMode: 'auto', overrides: { luna: 'yolo' }, restoreError: null },
    })
    expect(decodeToolApprovalModes({
      defaultMode: 'FUTURE_MODE' as '%future added value',
      overrides: [],
      restoreError: null,
    }).ok).toBe(false)
    expect(decodeToolApprovalModes({
      defaultMode: 'AUTO',
      overrides: [{ keeper: 'luna', mode: 'FUTURE_MODE' as '%future added value' }],
      restoreError: null,
    }).ok).toBe(false)

    // 2. decodeKeeperLinkedTasks
    const unknownUnion = decodeKeeperLinkedTasks({ __typename: '%other' }, 'luna')
    expect(unknownUnion.ok).toBe(false)
    if (!unknownUnion.ok) expect(unknownUnion.error.kind).toBe('decode')

    const unknownLifecycle = decodeKeeperLinkedTasks({
      __typename: 'TasksSnapshot',
      backlog: { todo: 0, claimed: 0, inProgress: 1, awaitingVerification: 0, done: 0, cancelled: 0 },
      currentTasks: [{
        id: 'Task:t1',
        taskId: 't1',
        title: 'Task 1',
        priority: 1,
        goalId: null,
        lastTransitionAt: '2026-12-15T00:00:00Z',
        lifecycle: { __typename: '%other' },
      }],
    }, 'luna')
    expect(unknownLifecycle.ok).toBe(false)
    if (!unknownLifecycle.ok) expect(unknownLifecycle.error.kind).toBe('decode')

    const scoped = decodeKeeperLinkedTasks({
      __typename: 'TasksSnapshot',
      backlog: { todo: 2, claimed: 1, inProgress: 3, awaitingVerification: 0, done: 19, cancelled: 0 },
      currentTasks: [{
        id: 'Task:t1',
        taskId: 't1',
        title: 'Task 1',
        priority: 1,
        goalId: 'g-1',
        lastTransitionAt: '2026-12-15T00:00:00Z',
        lifecycle: { __typename: 'TaskClaimed', assigneeName: 'luna' },
      }],
    }, 'luna')
    expect(scoped).toEqual({
      ok: true,
      value: {
        tasks: [{ id: 't1', title: 'Task 1', status: 'Claimed', priority: 1, goal_id: 'g-1', updated_at: '2026-12-15T00:00:00Z' }],
        workspaceScope: { total: 25, shown: 1 },
        retained: null,
      },
    })
  })
})
