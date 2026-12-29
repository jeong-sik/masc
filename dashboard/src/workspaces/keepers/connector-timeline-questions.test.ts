// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { chatFrame, chatResponse, runFinished, runStarted } from '../../test-support/keeper-run-frames'
import type { KeeperResolvedApprovalItem } from '../../types/gate'
import { gatePage } from './connector-decision-model'
import { ConnectorTimeline } from './connector-timeline'
import { clock } from './connector-timeline-labels'
import { connectorCalls, receiptRow, type TimelineRow } from './connector-timeline-model'
import type { TimelineAccounts } from './connector-timeline-columns'
import type { KeeperOwnership } from './types'

const accounts: TimelineAccounts = {
  mine: 'admin', personal: new Map(), nextAccounts: new Map(), operators: new Set(['moss', 'fern']),
  ownership: new Map<string, KeeperOwnership>([['moss', { kind: 'operator' }], ['fern', { kind: 'operator' }]]),
}
function gate(id: string, second: number, patch: Partial<KeeperResolvedApprovalItem> = {}) {
  const resolved: KeeperResolvedApprovalItem = {
    id, keeper_name: 'moss', tool_name: 'outside_text_auto', decision: 'approve',
    decision_raw: 'approve', decision_reason: null, actor: null, decision_source: 'auto_judge',
    turn_id: null, task_id: null, goal_id: null, resolved_at: new Date(2026, 11, 1, 11, 20, second).toISOString(),
    summary_status: { status: 'not_requested' }, exact_attempt: { state: 'unbound' }, ...patch,
  }
  return gatePage({ queue: [], resolved: { rows: [resolved], partial: false, windowMinutes: 1440 },
    rowsLeftOut: false }, accounts.operators, []).rows[0]!
}
const timeline = (rows: readonly TimelineRow[], roster = accounts) =>
  html`<${ConnectorTimeline} rows=${rows} accounts=${roster} sources=${[]} renderResult=${() => null} />`
const first = gate('start', 10)
const second = gate('second', 12)

describe('Connector timeline questions', () => {
  beforeEach(() => {
    authSession.value = makeSignedInSession()
  })
  afterEach(() => {
    cleanup()
    resetAuthStateForTests()
    vi.unstubAllGlobals()
  })

  it('keeps a decision boundary even if a filter hides it, and keeps later arrivals out of the selection', async () => {
    const refused = gate('refused', 14, { decision: 'reject', decision_reason: 'no' })
    const manual = gate('manual', 18, { decision_source: 'human_operator' })
    const after = gate('after', 16)
    const view = render(timeline([second, refused, manual, first, after]))
    const group = () => within(view.getByRole('region', { name: /moss · 자동 승인/ }))
    fireEvent.click(group().getByRole('checkbox'))
    fireEvent.change(view.getByRole('combobox', { name: '활동 상태' }), { target: { value: 'approved' } })
    await waitFor(() => expect(view.container.querySelector('[data-outcome="rejected"]')).toBeNull())
    expect((group().getByRole('checkbox') as HTMLInputElement).checked).toBe(true)
    const later = gate('new', 13)
    view.rerender(timeline([later, second, refused, after, manual, first]))
    expect((group().getByRole('checkbox') as HTMLInputElement).indeterminate).toBe(true)
    fireEvent.click(group().getByRole('button'))
    const selected = (row: TimelineRow) => (within(view.getByText(clock.format(row.instant!)).closest('article')!)
      .getByRole('checkbox') as HTMLInputElement).checked
    expect(selected(first)).toBe(true)
    expect(selected(second)).toBe(true)
    expect(selected(later)).toBe(false)
    expect(selected(after)).toBe(false)
    expect(selected(manual)).toBe(false)
  })

  it('keeps a thread selection separate from the disclosure and from later replies', () => {
    const message = (id: string, ts: number) => receiptRow({
      id: id.repeat(64), keeper: 'moss', ts, label: 'desk', tenantId: 'T1', service: 'slack', kind: 'message',
      state: 'received', http: null, message: { status: 'shown', author: '하늘', authorId: 'U1', writer: 'sender',
        text: id, truncated: false, context: { kind: 'thread', id: 'e'.repeat(64) } },
    })
    const original = [message('a', 400), message('b', 405)]
    const view = render(timeline(original))
    const thread = () => within(view.getByRole('region', { name: /^스레드 / }))
    fireEvent.click(thread().getByRole('checkbox'))
    expect(thread().getByRole('button', { expanded: false })).toBeTruthy()
    view.rerender(timeline([...original, message('c', 410)]))
    expect(thread().getByRole('checkbox')).toHaveProperty('indeterminate', true)
    fireEvent.click(thread().getByRole('button', { expanded: false }))
    const attached = (id: string) => within(thread().getByText(id).closest('article')!).getByRole('checkbox')
    expect(attached('b')).toHaveProperty('checked', true)
    expect(attached('c')).toHaveProperty('checked', false)
    fireEvent.click(attached('a'))
    fireEvent.click(thread().getByRole('button', { name: '스레드 접기' }))
    expect(thread().getByRole('checkbox')).toHaveProperty('indeterminate', true)
    fireEvent.click(thread().getByRole('checkbox'))
    expect(thread().getByRole('checkbox')).toHaveProperty('checked', true)
  })

  it('sends the selected loaded thread across page boundaries, including its older outgoing replies', async () => {
    // Observed ranks of a conversation in an interleaved timeline. All
    // outgoing messages were beyond the first display page.
    const incoming = [1, 32, 36, 62, 84, 87, 91, 94]
    const outgoing = [60, 65, 82, 83, 89]
    const receiptId = (rank: number) => rank.toString(16).padStart(64, '0')
    const records = Array.from({ length: 94 }, (_, index) => {
      const rank = index + 1
      const sent = outgoing.includes(rank)
      const sameThread = sent || incoming.includes(rank)
      return receiptRow({
        id: receiptId(rank), keeper: 'moss', ts: 500 - rank, label: 'desk', tenantId: 'T1', service: 'slack', http: null,
        ...(sent ? { kind: 'reply', state: 'confirmed' } as const : { kind: 'message', state: 'received' } as const),
        message: { status: 'shown', author: null, authorId: null, writer: sent ? 'keeper' : 'sender',
          text: 'private', truncated: false, context: { kind: 'thread', id: sameThread ? 'thread' : 'other-' + rank } },
      })
    })
    const received: { activity_id: string; flow: string }[] = []
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
      if (url.pathname !== '/api/v1/keepers/chat/stream') return new Response(null, { status: 404 })
      const request = JSON.parse(String(init?.body))
      for (const { v } of request.surface_context.fields) received.push({ activity_id: v.activity_id, flow: v.flow })
      return chatResponse([chatFrame(runStarted({ operationId: request.request_id, state: 'Running', queuedCount: 0 })),
        chatFrame(runFinished())])
    })
    const view = render(timeline(records))
    const thread = () => within(view.getByRole('region', { name: /^스레드 / }))
    fireEvent.click(thread().getByRole('checkbox'))
    fireEvent.click(view.getByRole('button', { name: /더 보기 ·/ }))
    expect(thread().getByRole('checkbox')).toHaveProperty('checked', true)
    fireEvent.click(view.getByRole('button', { name: 'Keeper에게 묻기' }))
    fireEvent.click(await view.findByRole('button', { name: '흐름 정리' }))
    fireEvent.click(view.getByRole('button', { name: '보내기' }))
    await waitFor(() => expect(received).toEqual([...incoming, ...outgoing].sort((a, b) => b - a)
      .map(rank => ({ activity_id: receiptId(rank), flow: outgoing.includes(rank) ? 'out' : 'in' }))))
  })

  it('does not forward private content across Keepers or grant write access to a reader', () => {
    const stranger = gate('stranger', 5, { keeper_name: 'fern' })
    const view = render(timeline([first, stranger]))
    fireEvent.click(view.getByRole('checkbox', { name: /moss/ }))
    expect((view.getByRole('checkbox', { name: /fern/ }) as HTMLInputElement).disabled).toBe(true)
    fireEvent.click(view.getByRole('button', { name: 'Keeper에게 묻기' }))
    view.rerender(timeline([first, stranger], { ...accounts, ownership: new Map<string, KeeperOwnership>([
      ['moss', { kind: 'person', ownerAccountId: 'unrelated-account' }], ['fern', { kind: 'unknown' }],
    ]) }))
    expect(view.queryByRole('dialog')).toBeNull()
    expect(view.queryByRole('checkbox')).toBeNull()
    act(() => { authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' }) })
    view.rerender(timeline([first, stranger]))
    expect(view.queryByRole('checkbox')).toBeNull()
  })

  it('checks an interrupted reply using its exact operation and submits neither hidden rows nor raw call values', async () => {
    const calls = connectorCalls({ name: 'moss', connections: [
      { providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } },
    ] }, [{
      keeper: 'moss', tool: 'github_get_pr_info', ts: 400, duration_ms: 10, record_kind: 'tool_call',
      execution_id: 'observed-call', input: { password: 'private-input' }, output: 'private-output', outcome: 'succeeded',
    }])
    const chat = receiptRow({
      id: 'c'.repeat(64), keeper: 'moss', ts: 405, label: null, tenantId: null, service: 'slack', kind: 'post',
      state: 'not_sent', http: null, message: { status: 'shown', author: null, authorId: null, writer: 'keeper',
        text: 'private-chat', truncated: false },
    })
    const posts: string[] = []
    let operationId = ''
    let settled = false
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
      if (url.pathname === '/api/v1/keepers/chat/stream') {
        posts.push(String(init?.body))
        operationId = JSON.parse(posts[0]!).request_id
        return chatResponse([chatFrame(runStarted({ operationId, state: 'Running', queuedCount: 0 }))])
      }
      if (operationId && url.pathname === '/api/v1/keepers/moss/chat/operations/' + operationId) {
        return Response.json({ schema: 'masc.keeper_chat_operation.v1', operation_id: operationId,
          state: settled ? 'Succeeded' : 'Running' })
      }
      if (url.pathname === '/api/v1/keepers/moss/chat/events' && url.searchParams.get('operation_id') === operationId) {
        return Response.json({ events: settled ? [{ type: 'text_delta', text: 'restored-answer' }, { type: 'run_finished' }] : [] })
      }
      return new Response(null, { status: 404 })
    })
    const view = render(timeline([...calls, chat, first]))
    for (const box of view.getAllByRole('checkbox')) fireEvent.click(box)
    fireEvent.change(view.getByLabelText('Keeper, 서비스, 작업 검색'), { target: { value: 'github' } })
    fireEvent.click(view.getByRole('button', { name: 'Keeper에게 묻기' }))
    fireEvent.click(await view.findByRole('button', { name: '현재 목록만 남기기' }))
    fireEvent.click(view.getByRole('button', { name: '흐름 정리' }))
    expect(posts).toEqual([])
    fireEvent.click(view.getByRole('button', { name: '보내기' }))
    const recover = await view.findByRole('button', { name: '답변 다시 확인' })
    settled = true
    fireEvent.click(recover)
    await view.findByText('restored-answer')
    expect(posts).toHaveLength(1)
    const request = JSON.parse(posts[0]!)
    expect(request.surface_context.fields.map(({ v }: { v: object }) => v)).toEqual([{
      at: new Date(400000).toISOString(), flow: 'tool', service: 'github', outcome: 'succeeded',
      tool: 'github_get_pr_info', execution_id: 'observed-call',
    }])
    expect(posts[0]).not.toMatch(/private-input|private-output|private-chat/)
  })

  it('retains focus on the next attachment remove button or textarea after removal and marks Send aria-busy while pending', async () => {
    const manual = gate('manual', 18, { decision_source: 'human_operator' })
    let operationId = ''
    let resolveStream!: (res: Response) => void
    vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
      if (url.pathname === '/api/v1/keepers/chat/stream') {
        operationId = JSON.parse(String(init?.body)).request_id
        return new Promise<Response>((resolve) => {
          resolveStream = resolve
        })
      }
      return new Response(null, { status: 404 })
    })

    const view = render(timeline([first, manual]))
    for (const box of view.getAllByRole('checkbox')) fireEvent.click(box)
    fireEvent.click(view.getByRole('button', { name: 'Keeper에게 묻기' }))

    const dialog = await view.findByRole('dialog')
    const summary = within(dialog).getByText(/선택한 기록 2건/)
    const details = summary.closest('details') as HTMLDetailsElement
    details.open = true

    const initialRemoves = within(details).getAllByRole('button', { name: /첨부 해제$/ })
    expect(initialRemoves).toHaveLength(2)

    // Removing the first attachment moves focus to the surviving second remove button
    fireEvent.click(initialRemoves[0]!)
    await waitFor(() => {
      const remaining = within(details).getAllByRole('button', { name: /첨부 해제$/ })
      expect(remaining).toHaveLength(1)
      expect(document.activeElement).toBe(remaining[0])
    })

    // Removing the last attachment moves focus to the question textarea
    const lastRemove = within(details).getByRole('button', { name: /첨부 해제$/ })
    fireEvent.click(lastRemove)
    const textarea = within(dialog).getByRole('textbox', { name: 'Keeper에게 할 질문' })
    await waitFor(() => {
      expect(document.activeElement).toBe(textarea)
    })

    // Re-select a record, send a question, and verify Send button exposes aria-busy="true" while streaming
    fireEvent.click(view.getByRole('button', { name: '질문 패널 닫기' }))
    fireEvent.click(view.getAllByRole('checkbox')[0]!)
    fireEvent.click(view.getByRole('button', { name: 'Keeper에게 묻기' }))
    const openDialog = await view.findByRole('dialog')
    const promptInput = within(openDialog).getByRole('textbox', { name: 'Keeper에게 할 질문' })
    fireEvent.change(promptInput, { target: { value: '이 작업 결과 요약해 줘' } })
    const sendBtn = within(openDialog).getByRole('button', { name: '보내기' })
    fireEvent.click(sendBtn)

    await waitFor(() => {
      expect(sendBtn.getAttribute('aria-busy')).toBe('true')
    })

    await act(async () => {
      resolveStream(chatResponse([
        chatFrame(runStarted({ operationId, state: 'Running', queuedCount: 0 })),
        chatFrame({ type: 'TEXT_MESSAGE_CONTENT', delta: '요약 완료' }),
        chatFrame(runFinished()),
      ]))
    })
    await within(openDialog).findByText('요약 완료')
    await waitFor(() => {
      expect(sendBtn.getAttribute('aria-busy')).toBeNull()
    })
  })
})
