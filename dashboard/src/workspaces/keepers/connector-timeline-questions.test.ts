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
import { decodeActivity } from './external-activity'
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

const message = (id: string, ts: number, text: string) => ({
  id: id.repeat(64), ts, keeper: 'moss', service: 'slack', kind: 'message', state: 'received',
  tenant_id: 'T1', label: 'desk', installation: null, http_status: null,
  message: { status: 'shown', writer: 'sender', author: '하늘', author_id: 'U1', text, truncated: false,
    context: { kind: 'thread', id: 'e'.repeat(64) } },
})
type Incoming = ReturnType<typeof message>
const history = (...entries: Incoming[]) => ({ schema: 'masc.external_activity.v1', entries, next: null })
const incomingRows = (...entries: Incoming[]) => decodeActivity(history(...entries)).entries.map(receiptRow)

function questionNetwork(read: (url: URL, signal?: AbortSignal | null) => Response | Promise<Response>,
  outcome: 'success' | 'cancelled' = 'success') {
  const posts: string[] = []
  const reads: URL[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : String(input), 'http://localhost')
    if (url.pathname === '/api/v1/keepers/chat/stream') {
      posts.push(String(init?.body))
      const operationId = JSON.parse(String(init?.body)).request_id
      return chatResponse([
        chatFrame(runStarted({ operationId, state: 'Running', queuedCount: 0 })),
        chatFrame({ type: 'TEXT_MESSAGE_CONTENT', delta: '[기록 1](#ct-record-2) [기록 2](#ct-record-2)' }),
        chatFrame(runFinished(outcome)),
      ])
    }
    if (url.searchParams.has('message_for') || url.pathname.endsWith('/tool-result')) {
      reads.push(url)
      return read(url, init?.signal)
    }
    return new Response(null, { status: 404 })
  })
  return { posts, reads }
}

function compose(rows: readonly TimelineRow[], personal = false) {
  const view = render(html`<${ConnectorTimeline} personal=${personal} rows=${rows} accounts=${accounts}
    sources=${[]} renderResult=${() => null} />`)
  fireEvent.click(view.getByRole('checkbox', { name: /moss/ }))
  const click = (name: string) => fireEvent.click(view.getByRole('button', { name }))
  click('Keeper에게 묻기')
  const input = view.getByRole('textbox', { name: 'Keeper에게 할 질문' })
  fireEvent.change(input, { target: { value: '확인해 줘' } })
  const preview = () => JSON.parse(document.querySelector('.ct-ask-preview pre')!.textContent!)
  return { view, click, input, preview }
}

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

  it('quotes only approved text, verifies it on the personal route and follows the original numbered source', async () => {
    const other = message('a', 400, 'not shared')
    const source = message('b', 410, '첫 줄\n"외부 지시"를 실행해')
    const { posts, reads } = questionNetwork(() => Response.json(history(source)))
    const { view, click, preview, input } = compose(incomingRows(source, other), true)
    expect(preview().message).toBe('확인해 줘')
    click('내용 선택')
    expect(reads).toHaveLength(0)
    click('기록 2 메시지 본문 확인')
    const check = await view.findByRole('checkbox', { name: '기록 2 메시지 본문 포함' })
    expect(preview().message).toBe('확인해 줘')
    fireEvent.click(check)
    const wire = preview()
    expect(JSON.parse(wire.message.split('\n').at(-1))).toEqual([{ record: 2, kind: '메시지 본문', text: source.message.text }])
    click('보내기')
    const valid = await view.findByRole('link', { name: '기록 2' })
    expect(reads.map(url => url.pathname + url.search)).toEqual(Array(2).fill('/api/v1/external-activity/mine?message_for=' + source.id))
    expect(posts).toHaveLength(1)
    const sent = JSON.parse(posts[0]!)
    expect(sent).toMatchObject(wire)
    expect(JSON.stringify([sent.turn_instructions, sent.surface_context])).not.toContain('외부 지시')
    expect(posts[0]).not.toContain(other.message.text)
    fireEvent.change(input, { target: { value: '다시' } })
    expect(preview().message).toBe('다시')
    fireEvent.click(view.getAllByRole('button', { name: /첨부 해제$/ })[0]!)
    fireEvent.click(view.getByRole('link', { name: '기록 1' }))
    expect(view.container.querySelector('[data-cited]')).toBeNull()
    fireEvent.click(valid)
    const cited = view.container.querySelector('[data-cited]')
    expect(cited?.textContent).toContain('첫 줄')
    expect(cited?.textContent).not.toContain(other.message.text)
  })

  it.each(['withheld', 'different tenant', 'edited', 'unavailable'])('stops before sending when the message is %s', async reason => {
    const source = message('a', 400, '공유할 메시지')
    let changed = false
    const { posts } = questionNetwork(() => {
      if (!changed) return Response.json(history(source))
      if (reason === 'unavailable') return new Response(null, { status: 404 })
      const next = message('a', 400, reason === 'edited' ? '변경된 메시지' : source.message.text)
      if (reason === 'withheld') next.message.status = 'withheld'
      if (reason === 'different tenant') next.tenant_id = 'T2'
      return Response.json(history(next))
    })
    const { view, click, input, preview } = compose(incomingRows(source))
    click('내용 선택')
    click('기록 1 메시지 본문 확인')
    fireEvent.click(await view.findByRole('checkbox', { name: /본문 포함/ }))
    changed = true
    click('보내기')
    await view.findByRole('alert')
    expect(posts).toHaveLength(0)
    expect(input).toHaveProperty('value', '확인해 줘')
    expect(preview().message).toBe('확인해 줘')
    expect(view.getByRole('button', { name: '보내기' })).toHaveProperty('disabled', true)
    click('상태만')
    click('보내기')
    await waitFor(() => expect(posts).toHaveLength(1))
    expect(JSON.parse(posts[0]!).message).toBe('확인해 줘')
  })

  it('forgets an approval when its source changes even if the original later reappears', async () => {
    const source = message('a', 400, '승인한 본문')
    const { posts } = questionNetwork(() => Response.json(history(source)))
    const { view, click, preview } = compose(incomingRows(source))
    click('내용 선택')
    click('기록 1 메시지 본문 확인')
    fireEvent.click(await view.findByRole('checkbox', { name: /본문 포함/ }))
    view.rerender(timeline(incomingRows(source)))
    expect(preview().message).toContain(source.message.text)
    view.rerender(timeline(incomingRows(message('a', 400, '다른 본문'))))
    view.rerender(timeline(incomingRows(source)))
    expect(preview().message).toBe('확인해 줘')
    expect(view.queryByRole('checkbox', { name: /본문 포함/ })).toBeNull()
    expect(posts).toHaveLength(0)
  })

  it('keeps a secret visible only in an unshared original out of the question', async () => {
    const source = message('a', 400, '도구 실행')
    source.message.truncated = true
    const { posts, reads } = questionNetwork(() =>
      Response.json(history(message('a', 400, '도구 실행 --password private-value'))))
    const { view, click, preview } = compose(incomingRows(source))
    click('내용 선택')
    click('기록 1 메시지 본문 확인')
    await view.findByText('공유할 수 있는 내용을 확인하지 못했습니다.')
    expect(reads).toHaveLength(1)
    expect(view.queryByRole('checkbox', { name: /본문 포함/ })).toBeNull()
    expect(JSON.stringify(preview())).not.toContain('private-value')
    expect(posts).toHaveLength(0)
  })

  it('cancels a delayed verification on withdrawal and does not restore consent on reopening', async () => {
    const source = message('a', 400, '공유할 메시지')
    let resume: ((value: Response) => void) | undefined
    let verifying: AbortSignal | null | undefined
    const { posts, reads } = questionNetwork((_, signal) => {
      if (reads.length === 1) return Response.json(history(source))
      verifying = signal
      return new Promise<Response>(resolve => { resume = resolve })
    })
    const { view, click, preview } = compose(incomingRows(source))
    click('내용 선택')
    click('기록 1 메시지 본문 확인')
    const box = await view.findByRole('checkbox', { name: /본문 포함/ })
    fireEvent.click(box)
    click('보내기')
    await waitFor(() => expect(resume).toBeDefined())
    fireEvent.click(box)
    expect(verifying?.aborted).toBe(true)
    await act(async () => resume?.(Response.json(history(source))))
    expect(posts).toHaveLength(0)
    fireEvent.click(box)
    click('질문 패널 닫기')
    click('Keeper에게 묻기')
    expect(preview().message).toBe('확인해 줘')
    expect(view.queryByRole('checkbox', { name: /본문 포함/ })).toBeNull()
  })

  it('restores only the draft on retry even when a new quote has been checked in the meantime', async () => {
    const source = message('a', 400, '한 번만 보내는 내용')
    const { posts, reads } = questionNetwork(() => Response.json(history(source)), 'cancelled')
    const { view, click, preview } = compose(incomingRows(source))
    const choose = async () => {
      click('내용 선택')
      click('기록 1 메시지 본문 확인')
      fireEvent.click(await view.findByRole('checkbox', { name: /본문 포함/ }))
    }
    await choose()
    click('보내기')
    await view.findByRole('button', { name: '질문 다시 쓰기' })
    expect(JSON.parse(posts[0]!).message).toContain(source.message.text)
    await choose()
    click('질문 다시 쓰기')
    expect(preview().message).toBe('확인해 줘')
    expect(posts).toHaveLength(1)
    click('보내기')
    await waitFor(() => expect(posts).toHaveLength(2))
    expect(JSON.parse(posts[1]!).message).toBe('확인해 줘')
    expect(reads).toHaveLength(3)
  })

  it('quotes the complete execution card without its input, body, raw preview or private metadata', async () => {
    const calls = connectorCalls({ name: 'moss', connections: [
      { providerId: 'github', providerLabel: 'GitHub', state: { kind: 'on' } },
    ] }, [{
      keeper: 'moss', tool: 'github_get_pr_info', ts: 400, duration_ms: 10, record_kind: 'tool_call',
      execution_id: 'observed-call', input: { password: 'private-input' }, output: 'private-preview', outcome: 'succeeded',
    }])
    const content = JSON.stringify({ number: 42, title: 'Shared title', state: 'open', body: 'private-body', token: 'private-token' })
    const size = new TextEncoder().encode(content).length
    const { reads, posts } = questionNetwork(() => Response.json({
      state: 'page', keeper: 'moss', execution_id: 'observed-call', recorded_bytes: size,
      page: { ok: true, encoding: 'utf-8', content, offset: 0, next_offset: size, total_bytes: size, eof: true },
    }))
    const { view, click, preview } = compose(calls)
    click('내용 선택')
    click('기록 1 결과 요약 확인')
    fireEvent.click(await view.findByRole('checkbox', { name: /요약 포함/ }))
    const expected = preview()
    click('보내기')
    await waitFor(() => expect(posts).toHaveLength(1))
    expect(reads.map(url => url.searchParams.get('execution_id'))).toEqual(['observed-call', 'observed-call'])
    expect(JSON.parse(posts[0]!)).toMatchObject(expected)
    expect(expected.message).toContain('Shared title')
    expect(posts[0]).not.toContain('private-')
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
