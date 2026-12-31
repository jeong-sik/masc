// @vitest-environment jsdom
import { act, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../../fixtures/observer/headers'
import type { CollaborationBranch } from '../../api/keeper-turn-collaboration'
import { authSession, currentSessionEpoch } from '../../core/auth'
import { observerConnected, startObserverStream, subscribeObserverFrames } from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseChatMessageBlocks } from './chat-blocks'
import { decodeHistoryRow } from './chat-history-api'
import { delegationAnchors, KeeperChatDelegations } from './keeper-chat-delegations'
import { KeeperChatTab } from './keeper-chat-tab'
import { finishObserver, makeRosterKeeper, queuedOperations, setUpKeeperScreens } from './keeper-screens.test-fixture'
import type { ChatTranscriptEntry } from './types'

const json = (data: unknown) => new Response(JSON.stringify(data), { headers: { 'Content-Type': 'application/json' } })
const turn = 'direct#41'
const operation = 'a'.repeat(64)
const span = (turnRef: string) => ({ turnRef, openedAt: 11, closedAt: 17 })
const dispatched: CollaborationBranch = {
  peer: 'beta', operationRef: operation, relation: 'DISPATCHED', state: 'RUNNING',
  createdAt: 4, startedAt: 5, settledAt: null, execution: null, returns: [],
}
const done: CollaborationBranch = {
  ...dispatched, state: 'SUCCEEDED', settledAt: 17, execution: span('beta#6'), returns: [span('direct#508')],
}
const status = (branches: CollaborationBranch[], partial = false) =>
  json({ data: { keeperTurnCollaboration: { branches, partial } } })
const reply = (text: string | null, state = text === null ? 'MISSING' : 'AVAILABLE') =>
  json({ data: { keeperTurnCollaboration: { reply: { status: state, text } } } })

describe('following a delegation at the original reply', () => {
  setUpKeeperScreens()
  afterEach(() => vi.unstubAllGlobals())

  it('only selects a visible private reply of the exact direct turn with typed tool evidence', () => {
    const tool: ChatTranscriptEntry = {
      role: 'tool', id: 'call', ts: 1, turnRef: turn, toolName: 'masc_keeper_delegate', content: '{}',
    }
    const assistant: ChatTranscriptEntry = { role: 'assistant', id: 'answer', ts: 2, turnRef: turn, content: 'Sent' }
    const visible = [assistant, { ...assistant, id: 'echo' }].map(msg => ({ msg, blocks: parseChatMessageBlocks(msg) }))
    expect([...delegationAnchors([tool, tool, assistant], visible, true)]).toEqual([['answer', 'turn']])
    expect(delegationAnchors([tool, assistant], visible, false).size).toBe(0)
    expect(delegationAnchors([tool, assistant], [], true).size).toBe(0)
    expect(delegationAnchors([
      { ...tool, turnRef: 'other#41' }, { ...tool, toolName: 'masc_keeper_delegate_status' },
      { ...assistant, content: 'masc_keeper_delegate', toolCalls: [{ name: 'masc_keeper_delegate', inferredName: true }] },
    ], visible, true).size).toBe(0)
    const inline = { ...assistant, toolCalls: [{ name: 'masc_keeper_delegate' }] }
    expect([...delegationAnchors([inline], [{ msg: inline, blocks: parseChatMessageBlocks(inline) }], true)])
      .toEqual([['answer', 'turn']])
  })

  it('joins only visible, execution-backed autonomous steps without needing an assistant body', () => {
    const autonomous = (id: string, execution?: string) => {
      const msg = decodeHistoryRow({
        id, role: 'assistant', ts: 5, content: null, turn_ref: id, autonomous_turn: { turn_id: id },
        blocks: [{ t: 'trace', trace: [{ kind: 'tool', name: 'masc_keeper_delegate', execution_id: execution }] }],
      })
      if (!msg) throw new Error('missing autonomous turn')
      return { msg, blocks: parseChatMessageBlocks(msg) }
    }
    const rows = [autonomous('trace#10'), autonomous('trace#11', 'exec-2')]
    expect([...delegationAnchors([], rows, true)]).toEqual([['trace#11', 'turn']])
    expect(delegationAnchors([], rows, false).size).toBe(0)
    expect(delegationAnchors([], [], true).size).toBe(0)
  })

  it('requires the same delivery and native request to follow an approval', () => {
    const tool = (id: string): ChatTranscriptEntry => ({
      role: 'tool', id: 'tool', ts: 1, turnRef: turn, toolName: 'masc_keeper_delegate', content: '{}',
      deliveryProvenance: {
        delivery_key: { kind: 'operation', operation_id: id },
        transcript_slot: { kind: 'tool_delivery', ordinal: 1 },
      },
    })
    const waiting: ChatTranscriptEntry = {
      role: 'assistant', id: 'w', ts: 2, turnRef: turn, content: 'OK',
      deliveryProvenance: {
        delivery_key: { kind: 'operation_native', operation_id: 'first', continuation_id: 'run' },
        transcript_slot: { kind: 'terminal_result' },
      },
    }
    const entries = [{ msg: waiting, blocks: parseChatMessageBlocks(waiting) }]
    expect(delegationAnchors([tool('first')], entries, true).get('w')).toBe('waiting')
    expect(delegationAnchors([tool('other')], entries, true).get('w')).toBe('turn')
    expect(delegationAnchors([tool('first')], entries, false).size).toBe(0)
  })

  it('loads a later turn and its reply only on their own clicks and drops both on lost access', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const calls: object[] = []
    const keeper = 'alpha'
    const later = 'another-trace#511'
    const parent = { keeper, turn, followApproval: true }
    const child = { keeper, turn: later, followApproval: false }
    const selected = { keeper, turn: later, peer: 'beta', operation, execution: 'beta#6' }
    let allowed = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return json({ messages: [
        { id: 'request', role: 'user', ts: 1, content: 'Check',
          delivery_key: { kind: 'operation', operation_id: 'first' }, transcript_slot: { kind: 'accepted_user' } },
        { id: 'call', role: 'tool', ts: 2, turn_ref: turn, tool_call_name: 'masc_keeper_delegate', content: '{}',
          delivery_key: { kind: 'operation', operation_id: 'first' }, transcript_slot: { kind: 'tool_delivery', ordinal: 1 } },
        { id: 'wait', role: 'assistant', ts: 3, turn_ref: turn, content: 'Waiting',
          delivery_key: { kind: 'operation_native', operation_id: 'first', continuation_id: 'run' },
          transcript_slot: { kind: 'terminal_result' } },
      ], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.endsWith('/graphql') && init?.method === 'POST') {
        const { operationName, variables } = JSON.parse(String(init.body))
        if (operationName === 'KeeperTurnCollaborationQuery' || operationName === 'KeeperChatDelegationReplyQuery') {
          calls.push(variables)
          if (init.cache !== 'no-store' || !allowed) return json({ data: { keeperTurnCollaboration: null } })
          if (operationName === 'KeeperChatDelegationReplyQuery') return reply('Returned after approval')
          if (variables.turn === later) return status([done])
          return json({ data: { keeperTurnCollaboration: {
            branches: [], partial: false, approvalHandoff: { pending: false, turns: [span(later)] },
          } } })
        }
      }
      return json({ rows: [] })
    }))
    const screen = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper({ name: keeper })}
      onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const open = await screen.findByRole('button', { name: '이 턴의 위임 보기' })
    expect(open.closest('article')?.querySelector('.kp-msg-body')?.textContent).toContain('Waiting')
    expect(screen.getByRole('button', { name: '후속 턴 #511 보기' }).title).toBe(later)
    expect(screen.queryByRole('list', { name: '위임한 작업' })).toBeNull()
    expect(calls).toEqual([parent])
    fireEvent.click(open)
    const show = await screen.findByRole('button', { name: '동료 답변 보기' })
    expect(calls).toEqual([parent, child])
    fireEvent.click(show)
    const text = await screen.findByRole('region', { name: 'beta의 답변' })
    expect(text.textContent).toBe('Returned after approval')
    expect(calls).toEqual([parent, child, selected])
    allowed = false
    fireEvent.click(screen.getByRole('button', { name: '위임 기록 새로고침' }))
    await waitFor(() => expect(text.isConnected).toBe(false))
    expect(open.isConnected).toBe(false)
    expect(calls).toEqual([parent, child, selected, parent])
  })

  it('refreshes an outstanding decision and refuses ambiguous, cyclic and malformed turn references', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    let handoff = { pending: true, turns: [] as ReturnType<typeof span>[] }
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let scans = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === '/api/v1/auth/events') return new Response(new ReadableStream<Uint8Array>({
        start: c => { observer = c },
      }), { headers: observerHeaders })
      scans++
      return json({ data: { keeperTurnCollaboration: { branches: [], partial: false, approvalHandoff: handoff } } })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const source = { keeper: 'alpha', turn, epoch: currentSessionEpoch(), openTurn: vi.fn(), followApproval: true }
    const screen = render(html`<${KeeperChatDelegations} source=${source} />`)
    await screen.findByText(/후속 턴을 확인하지 못한 승인 요청/)
    await act(async () => {
      const ready = new Promise<void>(resolve => {
        const off = subscribeObserverFrames(() => { off(); resolve() })
      })
      observer?.enqueue(new TextEncoder().encode('data: ' + JSON.stringify({
        type: 'keeper_turn_succeeded', name: 'alpha', elapsed_ms: 22, ts_unix: 18,
      }) + '\n\n'))
      await ready
    })
    expect(scans).toBe(1)
    const next = span('direct#52')
    const refresh = () => fireEvent.click(screen.getByRole('button', { name: '위임 기록 새로고침' }))
    for (const turns of [[next, next], [span(turn)], [span('bad-ref')]]) {
      handoff = { pending: false, turns: [next] }
      refresh()
      fireEvent.click(await screen.findByRole('button', { name: '후속 턴 #52 보기' }))
      expect(source.openTurn).toHaveBeenCalledWith(next.turnRef)
      handoff = { pending: false, turns }
      refresh()
      await screen.findByRole('alert')
      expect(screen.queryByRole('button', { name: '이 턴의 위임 보기' })).toBeNull()
    }
    handoff = { pending: false, turns: [] }
    refresh()
    await waitFor(() => expect(screen.queryByRole('button')).toBeNull())
    screen.unmount()
    await finishObserver(observer, stream)
  })

  it('follows both sides on sight, stops waiting on cancellation and requests only the selected reply', async () => {
    const keeper = makeRosterKeeper({ name: 'alpha' })
    let observer: ReadableStreamDefaultController<Uint8Array> | undefined
    let show: (() => void) | undefined
    vi.stubGlobal('IntersectionObserver', class {
      constructor(private readonly see: (events: { isIntersecting: boolean }[]) => void) {}
      observe(node: Element) {
        if (node.classList.contains('kp-chat-delegations')) show = () => this.see([{ isIntersecting: true }])
      }
      disconnect() {}
      unobserve() {}
    })
    const calls: { operationName: string; variables: object; cache?: string }[] = []
    const cancelled: CollaborationBranch = {
      ...dispatched, peer: 'gamma', operationRef: 'b'.repeat(64), state: 'CANCELLED', startedAt: null, settledAt: 7,
    }
    let failed: CollaborationBranch = {
      ...dispatched, peer: 'delta', operationRef: 'd'.repeat(64), state: 'FAILED', settledAt: 9,
    }
    const incoming: CollaborationBranch = { ...dispatched, operationRef: 'c'.repeat(64), relation: 'RECEIVED' }
    let edge = dispatched
    let allowed = true
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/auth/events') return new Response(new ReadableStream<Uint8Array>({
        start: c => { observer = c },
      }), { headers: observerHeaders })
      if (url.includes('/chat/history/page')) return json({ messages: [
        { id: 'first', role: 'assistant', ts: 1, turn_ref: 'direct#40', content: 'masc_keeper_delegate' },
        { id: 'call', role: 'tool', ts: 2, turn_ref: turn, tool_call_name: 'masc_keeper_delegate', content: '{}',
          delivery_key: { kind: 'operation_native', operation_id: 'first', continuation_id: 'after-approval' },
          transcript_slot: { kind: 'tool_call', execution_id: 'exec', ordinal: 0 } },
        { id: 'answer', role: 'assistant', ts: 3, turn_ref: turn, content: 'Asked the team',
          delivery_key: { kind: 'operation', operation_id: 'first' }, transcript_slot: { kind: 'terminal_result' } },
      ], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.endsWith('/graphql') && init?.method === 'POST') {
        const { operationName, variables } = JSON.parse(String(init.body))
        if (operationName === 'KeeperTurnCollaborationQuery' || operationName === 'KeeperChatDelegationReplyQuery') {
          calls.push({ operationName, variables, cache: init.cache })
          if (operationName === 'KeeperChatDelegationReplyQuery') return reply('<img src="/must-not-load">')
          return allowed ? status([edge, incoming, failed, cancelled]) : status([], true)
        }
      }
      return json({ rows: [] })
    }))
    const stream = startObserverStream({ autoReconnect: false })
    await waitFor(() => expect(observerConnected.value).toBe(true))
    const screen = render(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    await waitFor(() => expect(show).toBeDefined())
    expect(calls).toHaveLength(0)
    act(() => show?.())
    const list = await screen.findByRole('list', { name: '위임한 작업' })
    expect(list.closest('article')?.querySelector('.kp-msg-body')?.textContent).toContain('Asked the team')
    const states = () => within(list).getAllByRole('listitem').map(row => row.dataset.state)
    expect(states()).toEqual(['RUNNING', 'FAILED', 'CANCELLED'])
    expect(within(list).getAllByText('요청자 수신 미확인')).toHaveLength(2)
    expect(calls).toEqual([{ operationName: 'KeeperTurnCollaborationQuery',
      variables: { keeper: 'alpha', turn, followApproval: false }, cache: 'no-store' }])
    const succeeded = (name: string) => observer?.enqueue(new TextEncoder().encode(
      'data: ' + JSON.stringify({ type: 'keeper_turn_succeeded', name, elapsed_ms: 22, ts_unix: 18 }) + '\n\n'))
    edge = { ...done, returns: [] }
    await act(async () => { succeeded('unrelated'); succeeded('beta') })
    await waitFor(() => expect(states()).toEqual(['SUCCEEDED', 'FAILED', 'CANCELLED']))
    expect(calls).toHaveLength(2)
    expect(within(list).queryByRole('button', { name: /수신 턴 보기/ })).toBeNull()
    edge = done
    await act(async () => { succeeded('alpha') })
    await within(list).findByRole('button', { name: /수신 턴 보기/ })
    expect(calls).toHaveLength(3)
    // Only the failure can still notify the caller.
    expect(within(list).getAllByText('요청자 수신 미확인')).toHaveLength(1)
    failed = { ...failed, returns: [span('direct#509')] }
    await act(async () => { succeeded('alpha') })
    await waitFor(() => expect(within(list).getAllByRole('button', { name: /수신 턴 보기/ })).toHaveLength(2))
    expect(calls).toHaveLength(4)
    expect(within(list).queryByText('요청자 수신 미확인')).toBeNull()
    // Wait for both frames to go through the real stream before counting
    // requests. The caller and the cancelled peer can both do other work.
    await act(async () => {
      const delivered = new Promise<void>(resolve => {
        let remaining = 2
        const off = subscribeObserverFrames(() => {
          if (--remaining === 0) { off(); resolve() }
        })
      })
      succeeded('gamma')
      succeeded('alpha')
      await delivered
    })
    expect(calls).toHaveLength(4)
    fireEvent.click(within(list).getByRole('button', { name: '동료 답변 보기' }))
    const text = await within(list).findByRole('region', { name: 'beta의 답변' })
    expect(text.querySelector('img')).toBeNull()
    expect(text.textContent).toBe('<img src="/must-not-load">')
    expect(calls[4]).toEqual({ operationName: 'KeeperChatDelegationReplyQuery', cache: 'no-store',
      variables: { keeper: 'alpha', turn, peer: 'beta', operation, execution: 'beta#6' } })
    allowed = false
    fireEvent.click(screen.getByRole('button', { name: '위임 기록 새로고침' }))
    await waitFor(() => expect(list.isConnected).toBe(false))
    expect(calls[5]).toEqual(calls[0])
    expect(screen.getByText('일부 기록을 확인할 수 없습니다.').getAttribute('role')).toBe('status')
    expect(text.isConnected).toBe(false)
    screen.unmount()
    await finishObserver(observer, stream)
  })

  it.each([
    ['unreadable', () => reply('withheld', 'UNREADABLE'), 'alert', true],
    ['conflicting', () => reply('withheld', 'AMBIGUOUS'), 'alert', false],
    ['unavailable', () => json({ data: { keeperTurnCollaboration: { reply: null } } }), 'status', false],
    ['rejected query', () => json({ errors: [{ message: 'withheld' }] }), 'alert', false],
  ] as const)('handles %s without exposing text or offering an ineffective retry', async (_, response, role, retry) => {
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal('fetch', vi.fn(async (_: RequestInfo | URL, init?: RequestInit) =>
      JSON.parse(String(init?.body)).operationName === 'KeeperTurnCollaborationQuery' ? status([done]) : response()))
    const source = { keeper: 'alpha', turn, epoch: currentSessionEpoch(), openTurn: vi.fn() }
    const screen = render(html`<${KeeperChatDelegations} source=${source} />`)
    fireEvent.click(await screen.findByRole('button', { name: '동료 답변 보기' }))
    await waitFor(() => expect(screen.getByRole(role).textContent).not.toContain('불러오는 중'))
    expect(screen.queryByText(/withheld/)).toBeNull()
    expect(!!screen.queryByRole('button', { name: '답변 다시 조회' })).toBe(retry)
  })

  it('rejects a late reply after a session change, retries missing text, and opens the exact receiving turn', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    let release: ((response: Response) => void) | undefined
    let signal: AbortSignal | null | undefined
    let opens = 0
    vi.stubGlobal('fetch', vi.fn(async (_: RequestInfo | URL, init?: RequestInit) => {
      const { operationName } = JSON.parse(String(init?.body))
      if (operationName === 'KeeperTurnCollaborationQuery') return status([done])
      opens++
      if (opens === 1) {
        signal = init?.signal
        return new Promise<Response>(resolve => { release = resolve })
      }
      return reply(opens === 2 ? null : 'current')
    }))
    const openTurn = vi.fn()
    const show = (epoch: number) => html`<${KeeperChatDelegations} source=${{ keeper: 'alpha', turn, epoch, openTurn }} />`
    const epoch = currentSessionEpoch()
    const screen = render(show(epoch))
    const open = () => screen.findByRole('button', { name: '동료 답변 보기' })
    fireEvent.click(await open())
    await waitFor(() => expect(release).toBeDefined())
    screen.rerender(show(epoch + 1))
    await waitFor(() => expect(signal?.aborted).toBe(true))
    await act(async () => release?.(reply('stale')))
    fireEvent.click(await open())
    fireEvent.click(await screen.findByRole('button', { name: '답변 다시 조회' }))
    const text = await screen.findByRole('region', { name: 'beta의 답변' })
    expect(text.textContent).toBe('current')
    expect(screen.queryByText('stale')).toBeNull()
    fireEvent.click(screen.getByRole('button', { name: /수신 턴 보기/ }))
    expect(openTurn).toHaveBeenCalledWith('direct#508')
    fireEvent.click(screen.getByRole('button', { name: '답변 접기' }))
    expect(text.isConnected).toBe(false)
  })

  it.each([
    ['request failure', () => new Response('upstream error', { status: 500 }), 'alert', '답변 조회 요청에 실패했습니다.'],
    ['missing reply', () => reply(null), 'status', '저장된 최종 답변이 없습니다.'],
    ['unreadable reply', () => reply('withheld', 'UNREADABLE'), 'alert', '동료의 대화 기록을 읽지 못했습니다.'],
  ] as const)('keeps retry button outside live region on %s and retries on click', async (_, failResponse, role, message) => {
    vi.stubGlobal('IntersectionObserver', undefined)
    let replyCalls = 0
    vi.stubGlobal('fetch', vi.fn(async (_: RequestInfo | URL, init?: RequestInit) => {
      const { operationName } = JSON.parse(String(init?.body))
      if (operationName === 'KeeperTurnCollaborationQuery') return status([done])
      replyCalls++
      return replyCalls === 1 ? failResponse() : reply('recovered reply')
    }))
    const source = { keeper: 'alpha', turn, epoch: currentSessionEpoch(), openTurn: vi.fn() }
    const screen = render(html`<${KeeperChatDelegations} source=${source} />`)
    fireEvent.click(await screen.findByRole('button', { name: '동료 답변 보기' }))
    const retry = await screen.findByRole('button', { name: '답변 다시 조회' })
    const live = screen.getByRole(role)
    expect(live.textContent).toBe(message)
    expect(live.querySelector('button')).toBeNull()
    expect(live.contains(retry)).toBe(false)
    expect(retry.closest('.kp-delegation-row')).toBe(live.closest('.kp-delegation-row'))
    fireEvent.click(retry)
    const recovered = await screen.findByRole('region', { name: 'beta의 답변' })
    expect(recovered.textContent).toBe('recovered reply')
    expect(replyCalls).toBe(2)
  })

  it('clears hoisted dispatch expansion across allowed: false -> true remount without auto-fetching reply', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    let allowed = true
    let replyCalls = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return json({ messages: [
        { id: 'call', role: 'tool', ts: 2, turn_ref: turn, tool_call_name: 'masc_keeper_delegate', content: '{}' },
        { id: 'answer', role: 'assistant', ts: 3, turn_ref: turn, content: 'Delegated' },
      ], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.endsWith('/graphql') && init?.method === 'POST') {
        const { operationName } = JSON.parse(String(init.body))
        if (operationName === 'KeeperTurnCollaborationQuery') {
          return allowed ? status([done], false) : status([], true)
        }
        if (operationName === 'KeeperChatDelegationReplyQuery') {
          replyCalls++
          return allowed ? reply('Peer answer text') : json({ data: { keeperTurnCollaboration: { reply: null } } })
        }
      }
      return json({ rows: [] })
    }))

    const screen = render(html`<${KeeperChatTab} keeper=${makeRosterKeeper({ name: 'alpha' })}
      onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const list = await screen.findByRole('list', { name: '위임한 작업' })
    fireEvent.click(within(list).getByRole('button', { name: '동료 답변 보기' }))
    const answer = await within(list).findByRole('region', { name: 'beta의 답변' })
    expect(answer.textContent).toBe('Peer answer text')
    expect(replyCalls).toBe(1)

    // Access drops: partial empty branches unmount <Dispatch> and must prune hoisted disclosure state.
    allowed = false
    fireEvent.click(screen.getByRole('button', { name: '위임 기록 새로고침' }))
    await waitFor(() => expect(screen.queryByRole('list', { name: '위임한 작업' })).toBeNull())
    expect(screen.queryByText('Peer answer text')).toBeNull()
    expect(replyCalls).toBe(1)

    // Access returns: remounted <Dispatch> must stay collapsed and must not auto-fetch the reply.
    allowed = true
    fireEvent.click(screen.getByRole('button', { name: '위임 기록 새로고침' }))
    const restoredList = await screen.findByRole('list', { name: '위임한 작업' })
    const toggleBtn = within(restoredList).getByRole('button', { name: '동료 답변 보기' })
    expect(toggleBtn.getAttribute('aria-expanded')).toBe('false')
    expect(within(restoredList).queryByRole('region', { name: 'beta의 답변' })).toBeNull()
    expect(replyCalls).toBe(1)
  })

  it('clears hoisted approval handoff and nested reply disclosures across access loss, collapse, and private permission loss', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const later = 'another-trace#511'
    let allowed = true
    let successorCalls = 0
    let replyCalls = 0
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url.includes('/chat/history/page')) return json({ messages: [
        { id: 'request', role: 'user', ts: 1, content: 'Check',
          delivery_key: { kind: 'operation', operation_id: 'first' }, transcript_slot: { kind: 'accepted_user' } },
        { id: 'call', role: 'tool', ts: 2, turn_ref: turn, tool_call_name: 'masc_keeper_delegate', content: '{}',
          delivery_key: { kind: 'operation', operation_id: 'first' }, transcript_slot: { kind: 'tool_delivery', ordinal: 1 } },
        { id: 'wait', role: 'assistant', ts: 3, turn_ref: turn, content: 'Waiting',
          delivery_key: { kind: 'operation_native', operation_id: 'first', continuation_id: 'run' },
          transcript_slot: { kind: 'terminal_result' } },
      ], has_more: false, next_cursor: null })
      if (url.includes('/chat/operations')) return json(queuedOperations())
      if (url.endsWith('/graphql') && init?.method === 'POST') {
        const { operationName, variables } = JSON.parse(String(init.body))
        if (operationName === 'KeeperTurnCollaborationQuery') {
          if (!allowed) return json({ data: { keeperTurnCollaboration: null } })
          if (variables.turn === later) {
            successorCalls++
            return status([done])
          }
          return json({ data: { keeperTurnCollaboration: {
            branches: [], partial: false, approvalHandoff: { pending: false, turns: [span(later)] },
          } } })
        }
        if (operationName === 'KeeperChatDelegationReplyQuery') {
          replyCalls++
          return reply('Nested reply text')
        }
      }
      return json({ rows: [] })
    }))

    const ownerKeeper = makeRosterKeeper({ name: 'alpha', ownership: { kind: 'operator' } })
    const screen = render(html`<${KeeperChatTab} keeper=${ownerKeeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)

    // Open both the approval handoff turn and its nested peer reply.
    fireEvent.click(await screen.findByRole('button', { name: '이 턴의 위임 보기' }))
    fireEvent.click(await screen.findByRole('button', { name: '동료 답변 보기' }))
    await screen.findByRole('region', { name: 'beta의 답변' })
    expect(successorCalls).toBe(1)
    expect(replyCalls).toBe(1)

    // Revoking collaboration access drops both the handoff disclosure and its nested reply disclosure.
    allowed = false
    fireEvent.click(screen.getByRole('button', { name: '위임 기록 새로고침' }))
    await screen.findByRole('alert')
    expect(screen.queryByRole('button', { name: '이 턴의 위임 보기' })).toBeNull()
    expect(screen.queryByRole('region', { name: 'beta의 답변' })).toBeNull()

    // Restoring access must not auto-open the handoff turn or auto-fetch its reply.
    allowed = true
    fireEvent.click(screen.getByRole('button', { name: '위임 기록 새로고침' }))
    const openHandoff = await screen.findByRole('button', { name: '이 턴의 위임 보기' })
    expect(openHandoff.getAttribute('aria-expanded')).toBe('false')
    expect(successorCalls).toBe(1)
    expect(replyCalls).toBe(1)

    // Manually re-opening the handoff turn must still leave the nested reply collapsed.
    fireEvent.click(openHandoff)
    const openReply = await screen.findByRole('button', { name: '동료 답변 보기' })
    expect(openReply.getAttribute('aria-expanded')).toBe('false')
    expect(successorCalls).toBe(2)
    expect(replyCalls).toBe(1)

    // Re-open reply, then manually collapse the handoff turn: nested reply must also reset.
    fireEvent.click(openReply)
    await screen.findByRole('region', { name: 'beta의 답변' })
    expect(replyCalls).toBe(2)
    fireEvent.click(screen.getByRole('button', { name: '이 턴의 위임 접기' }))
    fireEvent.click(await screen.findByRole('button', { name: '이 턴의 위임 보기' }))
    const afterCollapseReply = await screen.findByRole('button', { name: '동료 답변 보기' })
    expect(afterCollapseReply.getAttribute('aria-expanded')).toBe('false')
    expect(replyCalls).toBe(2)

    // Re-open reply, then drop and restore private read permission while KeeperChatView stays mounted
    // (operator keeper: admin -> worker -> admin keeps chat accessible while toggling canReadPrivate).
    fireEvent.click(afterCollapseReply)
    await screen.findByRole('region', { name: 'beta의 답변' })
    expect(replyCalls).toBe(3)
    const adminSession = authSession.value
    const chatListBeforeRoleDrop = screen.getByRole('log', { name: 'Keeper 대화 기록' })
    act(() => {
      authSession.value = makeSignedInSession({ role: 'worker', csrfToken: 'csrf-keeper-worker' })
    })
    await waitFor(() => expect(screen.queryByRole('button', { name: '이 턴의 위임 접기' })).toBeNull())
    expect(screen.queryByRole('region', { name: 'beta의 답변' })).toBeNull()
    expect(screen.getByRole('log', { name: 'Keeper 대화 기록' })).toBe(chatListBeforeRoleDrop)
    act(() => {
      authSession.value = adminSession
    })
    const afterPermHandoff = await screen.findByRole('button', { name: '이 턴의 위임 보기' })
    expect(afterPermHandoff.getAttribute('aria-expanded')).toBe('false')
    expect(successorCalls).toBe(3)
    expect(replyCalls).toBe(3)
    fireEvent.click(afterPermHandoff)
    const afterPermReply = await screen.findByRole('button', { name: '동료 답변 보기' })
    expect(afterPermReply.getAttribute('aria-expanded')).toBe('false')
    expect(replyCalls).toBe(3)
  })
})
