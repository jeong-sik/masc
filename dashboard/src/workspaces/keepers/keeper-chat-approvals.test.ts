// @vitest-environment jsdom

import { toolReceipt } from '../../test-support/keeper-decision'
import { ADMIN_DECISION_LOCKED, KEEPER_ANSWER_LOCKED } from '../../lib/gate-approval-labels'
import { act, cleanup, fireEvent, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import {
  pendingApprovals,
  pendingGateApprovals,
  resetShellStateForTests,
  shellToasts,
  submitFastToolApproval,
  type PendingApprovalItem,
  type PendingGateItem,
} from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  gqlDashboardGateData,
  gqlDashboardGatePendingItem,
  gqlDashboardGateQueueData,
  isDashboardGateQueueRead,
  isDashboardGateRead,
} from '../../test-support/gate-graphql'
import { renderInShell } from '../../test-support/relay-shell'
import { KEEPER_CHAT_INPUT_LABEL } from './keeper-chat-composer'
import { KeeperChatTab } from './keeper-chat-tab'
import { chatApprovalsOf, parseApprovalCommand } from './keeper-chat-approvals'
import type { KeeperRosterItem } from './types'

const KEEPER = 'fe-leader'

const keeper: KeeperRosterItem = {
  name: KEEPER,
  ownership: { kind: 'operator' },
  status: 'running',
  phase: 'idle',
  health: 'healthy',
  paused: false,
  keepalive_running: true,
  activation_mode: 'autonomous',
  runtime_id: 'claude-code',
  sandbox_profile: 'microvm',
  group: 'fe',
  context_ratio: null,
  context_tokens: null,
  context_max: null,
  context_unavailable_reason: null,
  attention: { state: 'clear' },
  runtime_blocker_summary: null,
  last_failure: null,
  directory_issue: null,
  turns_24h: 0,
  candle_balance_milli: null,
  portrait_equipment: null,
  chat_control_token: 'token',
  active_turn: null,
}

function gate(id: string, requestedAt: number, overrides: Partial<PendingGateItem> = {}): PendingGateItem {
  return {
    id, keeper: KEEPER, toolName: 'outside_text', phase: 'queued', waitsForPerson: true, waitingSec: 1,
    requestedAt, workspaceId: 'default', pushedToOperator: true, ...overrides,
  }
}

function tool(id: string, askedAt: number, overrides: Partial<PendingApprovalItem> = {}): PendingApprovalItem {
  return {
    approvalId: id, keeper: KEEPER, toolCallId: `call-${id}`, tool: 'Execute', args: '{"command":"ls"}', question: '',
    because: '', askedAt, timeoutSec: null, workspaceId: 'default', revision: `${id}:${askedAt}`, viewerCanAnswer: true, pushedToOperator: true,
    ...overrides,
  }
}

const heldInput = (text: string) => JSON.stringify({
  tool: 'keeper_surface_post', arguments: JSON.stringify({ text }), fingerprint: 'f', effect: 'posts_elsewhere',
  sources: ['slack_account'], scope: 's',
})

describe('approvals in the Keeper chat', () => {
  let queue: Record<string, unknown>[]
  let posts: { path: string; body: Record<string, unknown> }[]
  let gateReadFails: boolean
  let answer: (() => Promise<Response>) | null
  // A card takes no click right after it moved. The tests move the clock instead of waiting.
  let skew: number
  let stopped: number | null

  beforeEach(() => {
    bumpSessionEpoch()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    posts = []
    gateReadFails = false
    answer = null
    skew = 0
    stopped = null
    const now = performance.now.bind(performance)
    vi.spyOn(performance, 'now').mockImplementation(() => stopped ?? now() + skew)
    queue = [
      gqlDashboardGatePendingItem({ approvalId: 'appr-1', keeperName: KEEPER, toolName: 'outside_text', sequence: 1, waitsForPerson: true, inputJson: heldInput('first post') }),
      gqlDashboardGatePendingItem({ approvalId: 'appr-2', keeperName: KEEPER, toolName: 'outside_text', sequence: 2, waitsForPerson: true, inputJson: heldInput('second post') }),
    ]
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isDashboardGateRead(url)) {
        if (gateReadFails) return Response.json({ error: 'down' }, { status: 503 })
        return Response.json({ data: gqlDashboardGateData({
          approvalQueue: { __typename: 'DashboardGateApprovalQueueReady', items: queue },
        }) })
      }
      if (isDashboardGateQueueRead(url)) return Response.json({ data: gqlDashboardGateQueueData(queue) })
      const path = new URL(url, 'http://localhost').pathname
      if (init?.method === 'POST' && path !== '/graphql') {
        const body = JSON.parse(String(init.body)) as Record<string, unknown>
        posts.push({ path, body })
        if (answer !== null && path !== '/graphql' && !path.startsWith('/api/v1/keepers/chat')) return answer()
        if (path === '/api/v1/dashboard/gate/resolve' || path === '/api/v1/keepers/patchbay-review') {
          queue = queue.filter((row) => row.approvalId !== body.id)
          return Response.json({ ok: true, id: body.id, decision: body.decision, rule_id: null, rule_expires_at: null, audit_receipts: [] })
        }
        if (path === '/api/v1/keepers/tool-approval') return Response.json(toolReceipt(body))
        return Response.json({ error: 'fixture' }, { status: 409 })
      }
      return Response.json({ messages: [], operations: [], rows: [], has_more: false, next_cursor: null })
    }))
  })

  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  const open = () => {
    const view = renderInShell(html`<${KeeperChatTab} keeper=${keeper} onInspect=${vi.fn()} onMutated=${vi.fn()} />`)
    const composer = view.getByLabelText(KEEPER_CHAT_INPUT_LABEL) as HTMLTextAreaElement
    return {
      view,
      composer,
      card: (id: string) => view.container.querySelector<HTMLElement>(`[data-approval-id="${id}"]`),
      type: (text: string) => { fireEvent.input(composer, { target: { value: text } }) },
      send: () => { fireEvent.keyDown(composer, { key: 'Enter' }) },
    }
  }
  const button = (card: HTMLElement | null, name: RegExp) =>
    [...card!.querySelectorAll('button')].find((each) => name.test(each.textContent ?? ''))!
  const click = (element: HTMLElement) => {
    skew += 1000
    fireEvent.click(element)
  }
  const decisions = () => posts.filter(({ path }) => path === '/api/v1/dashboard/gate/resolve').map(({ body }) => body)
  const chats = () => posts.filter(({ path }) => path.startsWith('/api/v1/keepers/chat'))

  it('shows what the held call would do before it can be approved, and takes the card away once it is', async () => {
    pendingGateApprovals.value = [gate('appr-2', 200), gate('appr-1', 100)]
    const { view, card } = open()
    expect(button(card('appr-1'), /^승인/).disabled).toBe(true)
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    expect(card('appr-1')!.textContent).toContain('keeper_surface_post')
    expect(card('appr-1')!.textContent).toContain('다른 대화에 게시')
    expect(card('appr-1')!.querySelector('[data-field="text"] dd')!.textContent).toBe('first post')
    expect(card('appr-1')!.querySelector('details pre')!.textContent).toBe('{"text":"first post"}')
    expect([...view.container.querySelectorAll('[data-approval-id]')].map((each) => each.getAttribute('data-approval-id')))
      .toEqual(['appr-1', 'appr-2'])

    click(button(card('appr-1'), /^승인/))
    await waitFor(() => expect(card('appr-1')).toBeNull())
    expect(decisions()).toEqual([expect.objectContaining({ id: 'appr-1', decision: 'approve', remember_rule: false })])
    expect(card('appr-2')).not.toBeNull()
  })

  it('says who left the call to a person when a patch\'s judge did, in the judge\'s words', async () => {
    queue = [
      { ...queue[0], cableHandover: { __typename: 'DashboardGateCableHandoverJudgeAsks', patchId: 'calls', judgeId: 'call-check', note: 'who asked for this post?' } },
      { ...queue[1], cableHandover: { __typename: 'DashboardGateCableHandoverPatchesUnread', patchesUnread: true } },
    ]
    pendingGateApprovals.value = [gate('appr-2', 200), gate('appr-1', 100)]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('who asked for this post?'))
    expect(card('appr-1')!.textContent).toContain('call-check')
    expect(card('appr-1')!.textContent).toContain('calls')
    // No judge read this one, so it has no words to show.
    expect(card('appr-2')!.querySelector('.kp-approval-note')).toBeNull()
  })

  it('asks for a reason on the card before it refuses a Gate request', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { view, card } = open()
    await waitFor(() => expect(button(card('appr-1'), /^거절/).disabled).toBe(false))
    click(button(card('appr-1'), /^거절/))
    const reason = view.getByLabelText('거절 이유')
    fireEvent.keyDown(reason, { key: 'Enter' })
    expect(decisions()).toEqual([])
    fireEvent.input(reason, { target: { value: '문구를 고쳐 주세요' } })
    click(button(card('appr-1'), /^거절$|^거절 \//))
    skew += 1000
    fireEvent.keyDown(reason, { key: 'Enter' })
    await waitFor(() => expect(card('appr-1')).toBeNull())
    expect(decisions()).toEqual([expect.objectContaining({ id: 'appr-1', decision: 'reject', reason: '문구를 고쳐 주세요' })])
  })

  it('answers the top card from the composer and never sends the command to the Keeper', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)]
    const { card, composer, type, send } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    type('/승인')
    await waitFor(() => expect(card('appr-1')!.dataset.target).toBe('true'))
    send()
    await waitFor(() => expect(card('appr-1')).toBeNull())
    expect(composer.value).toBe('')
    type('/거절 다시 써 주세요')
    send()
    await waitFor(() => expect(card('appr-2')).toBeNull())
    expect(decisions()).toEqual([
      expect.objectContaining({ id: 'appr-1', decision: 'approve' }),
      expect.objectContaining({ id: 'appr-2', decision: 'reject', reason: '다시 써 주세요' }),
    ])
    expect(chats()).toEqual([])
  })

  it('does not move a typed command to the request that took the top place', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)]
    const { card, composer, type, send } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    type('/승')
    act(() => { pendingGateApprovals.value = [gate('appr-2', 200)] })
    type('/승인')
    // However often Enter is pressed: the operator has not read the request that is on top now.
    for (let press = 0; press < 3; press += 1) {
      send()
      await act(async () => { await Promise.resolve() })
    }
    expect(decisions()).toEqual([])
    expect(composer.value).toBe('/승인')
    expect(card('appr-2')!.textContent).not.toContain('/승인')
    type('')
    type('/승인')
    await waitFor(() => expect(card('appr-2')!.dataset.target).toBe('true'))
    send()
    await waitFor(() => expect(decisions()).toEqual([expect.objectContaining({ id: 'appr-2', decision: 'approve' })]))
  })

  it('gives a command kept while another tab was open no card to answer', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)]
    const before = open()
    await waitFor(() => expect(before.card('appr-1')!.textContent).toContain('first post'))
    before.type('/승인')
    await waitFor(() => expect(before.card('appr-1')!.dataset.target).toBe('true'))
    before.view.unmount()
    pendingGateApprovals.value = [gate('appr-2', 200)]

    const { card, composer, type, send } = open()
    await waitFor(() => expect(card('appr-2')!.textContent).toContain('second post'))
    expect(composer.value).toBe('/승인')
    expect(card('appr-2')!.dataset.target).toBeUndefined()
    expect(card('appr-2')!.textContent).not.toContain('/승인')
    for (let press = 0; press < 3; press += 1) {
      send()
      await act(async () => { await Promise.resolve() })
    }
    expect(decisions()).toEqual([])
    expect(composer.value).toBe('/승인')

    type('')
    type('/승인')
    await waitFor(() => expect(card('appr-2')!.dataset.target).toBe('true'))
    send()
    await waitFor(() => expect(decisions()).toEqual([expect.objectContaining({ id: 'appr-2', decision: 'approve' })]))
  })

  it('names the command on the card it will answer when an older request arrives above it', async () => {
    pendingGateApprovals.value = [gate('appr-2', 200)]
    const { card, type, send } = open()
    await waitFor(() => expect(card('appr-2')!.textContent).toContain('second post'))
    type('/승인')
    act(() => { pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)] })
    expect(card('appr-1')!.textContent).not.toContain('/승인')
    expect(card('appr-2')!.textContent).toContain('/승인')
    send()
    await waitFor(() => expect(decisions()).toEqual([expect.objectContaining({ id: 'appr-2' })]))
  })

  it('shows the request on every card', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    expect(card('appr-2')!.textContent).toContain('second post')
    expect(card('appr-2')!.querySelector('[data-field="text"]')!.closest('details')).toBeNull()
  })

  it('takes no click on a card that has just moved up under the pointer', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    skew += 1000
    stopped = performance.now()
    act(() => { pendingGateApprovals.value = [gate('appr-2', 200)] })
    stopped += 400
    fireEvent.click(button(card('appr-2'), /^승인/))
    fireEvent.click(button(card('appr-2'), /^거절/))
    stopped = null
    await act(async () => { await Promise.resolve() })
    expect(decisions()).toEqual([])
    click(button(card('appr-2'), /^승인/))
    await waitFor(() => expect(decisions()).toEqual([expect.objectContaining({ id: 'appr-2' })]))
  })

  it('takes no click right after a request has been read and has made its card taller', async () => {
    gateReadFails = true
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { view, card } = open()
    await view.findByRole('button', { name: '다시 불러오기' })
    gateReadFails = false
    skew += 1000
    stopped = performance.now()
    fireEvent.click(view.getByRole('button', { name: '다시 불러오기' }))
    await waitFor(() => expect(button(card('appr-1'), /^승인/).disabled).toBe(false))
    fireEvent.click(button(card('appr-1'), /^승인/))
    stopped = null
    await act(async () => { await Promise.resolve() })
    expect(decisions()).toEqual([])
  })

  it('does not send a kept reason with the second click of a double click on 거절', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { view, card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    click(button(card('appr-1'), /^거절/))
    fireEvent.input(view.getByLabelText('거절 이유'), { target: { value: '예전 이유' } })
    click(button(card('appr-1'), /^취소/))
    skew += 1000
    stopped = performance.now()
    fireEvent.click(button(card('appr-1'), /^거절/))
    fireEvent.click(button(card('appr-1'), /^거절 보내기/))
    fireEvent.keyDown(view.getByLabelText('거절 이유'), { key: 'Enter' })
    stopped = null
    skew += 1000
    fireEvent.keyDown(view.getByLabelText('거절 이유'), { key: 'Enter', repeat: true })
    await act(async () => { await Promise.resolve() })
    expect(decisions()).toEqual([])
    click(button(card('appr-1'), /^거절 보내기/))
    await waitFor(() => expect(decisions()).toEqual([expect.objectContaining({ decision: 'reject', reason: '예전 이유' })]))
  })

  it('sends one decision for two Enters, and keeps the command when the server refuses it', async () => {
    let settle: (response: Response) => void = () => {}
    answer = () => new Promise((resolve) => { settle = resolve })
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { card, composer, type, send } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    type('/승인')
    send()
    send()
    await waitFor(() => expect(decisions()).toHaveLength(1))
    await act(async () => { settle(Response.json({ error: 'refused' }, { status: 409 })) })
    await waitFor(() => expect(button(card('appr-1'), /^승인/).disabled).toBe(false))
    expect(decisions()).toHaveLength(1)
    expect(composer.value).toBe('/승인')
  })

  it('keeps what is typed while a decision is on its way', async () => {
    let settle: (response: Response) => void = () => {}
    answer = () => new Promise((resolve) => { settle = resolve })
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { card, composer, type, send } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    type('/승인')
    send()
    await waitFor(() => expect(decisions()).toHaveLength(1))
    type('다음 일은')
    queue = []
    await act(async () => { settle(Response.json({
      ok: true, id: 'appr-1', decision: 'approve', rule_id: null, rule_expires_at: null, audit_receipts: [],
    })) })
    await waitFor(() => expect(card('appr-1')).toBeNull())
    expect(composer.value).toBe('다음 일은')
  })

  it('locks a held call that is asked again under its id until the new one has been looked at', async () => {
    pendingApprovals.value = [tool('ap-1', 100)]
    const { card, type, send } = open()
    act(() => { pendingApprovals.value = [tool('ap-1', 100, { args: '{"command":"rm"}', revision: 'other' })] })
    expect(button(card('ap-1'), /^승인/).disabled).toBe(true)
    type('/승인')
    send()
    await act(async () => { await Promise.resolve() })
    expect(posts).toEqual([])
    click(button(card('ap-1'), /대상 새로고침/))
    click(button(card('ap-1'), /^승인/))
    await waitFor(() => expect(posts).toHaveLength(1))
  })

  it.each([
    ['no answer came back', () => Promise.reject(new TypeError('Failed to fetch')), '승인 결과를 확인하지 못했습니다'],
    ['the server failed after saving it', async () => Response.json({ error: 'delivery failed' }, { status: 503 }), '승인 결과를 확인하지 못했습니다'],
    ['the server refused it', async () => Response.json({ error: 'gone' }, { status: 404 }), '승인 실패'],
    ['the server is still starting', async () => Response.json({ error: 'booting', code: 'server_booting' }, { status: 503 }), '승인 실패'],
    ['the server says it applied nothing', async () => Response.json({ error: 'pending', code: 'tool_approval_review_pending' }, { status: 503 }), '승인 실패'],
  ] as const)('says what is known of a decision when %s', async (_, respond, said) => {
    answer = respond
    pendingGateApprovals.value = [gate('appr-1', 100)]
    pendingApprovals.value = [tool('ap-1', 200)]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    for (const id of ['appr-1', 'ap-1']) {
      const before = shellToasts.value.length
      click(button(card(id), /^승인/))
      await waitFor(() => expect(shellToasts.value.length).toBeGreaterThan(before))
      expect(shellToasts.value.at(-1)!.message).toContain(said)
    }
  })

  it('keeps the card and the composer from deciding a tool already being answered in the strip', async () => {
    const item = tool('ap-1', 200)
    pendingApprovals.value = [item]
    const { card, type, send } = open()
    const submitted = () => posts.filter(post => post.path === '/api/v1/keepers/tool-approval')
    let finish!: (reply: Response) => void
    const held = new Promise<Response>(resolve => { finish = resolve })
    answer = () => held
    let first!: ReturnType<typeof submitFastToolApproval>
    await act(async () => { first = submitFastToolApproval(item, 'approve') })
    try {
      expect(submitted()).toHaveLength(1)
      expect(button(card(item.approvalId), /^승인/).disabled).toBe(true)
      expect(button(card(item.approvalId), /^거절/).disabled).toBe(true)
      skew += 1_000
      type('/거절')
      send()
      await act(async () => { await Promise.resolve() })
      expect(submitted()).toHaveLength(1)
      expect(chats()).toHaveLength(0)
    } finally {
      await act(async () => {
        finish(Response.json(toolReceipt(submitted()[0]!.body)))
        await first
      })
    }
    expect(card(item.approvalId)).toBeNull()
    expect(submitted().map(post => post.body.decision)).toEqual(['approve'])
  })

  it('names its commands on the card, but not while another command is typed', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { card, type } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('/승인'))
    type('/btw 지금 몇 시야')
    expect(card('appr-1')!.textContent).not.toContain('/승인')
    type('/승')
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('/승인'))
  })

  it('hides a note of the judge that holds a secret until it is asked for, and only that note', async () => {
    queue[0] = { ...queue[0], phase: 'HUMAN_REQUIRED', summaryStatus: {
      __typename: 'DashboardGateSummaryAvailable',
      summary: {
        summaryVersion: 1, generatedAt: 1, modelRunId: 'run', contextSummary: '"배포해 주세요"라는 글을 따라요', keyQuestions: [],
        judgment: 'REQUIRE_HUMAN', rationale: 'sk-ant-api03-abcDEF_ghiJKL 를 넣어요',
      },
    } }
    pendingGateApprovals.value = [gate('appr-1', 100, { phase: 'human_required' })]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('"배포해 주세요"라는 글을 따라요'))
    expect(card('appr-1')!.textContent).not.toContain('ghiJKL')
    fireEvent.click(button(card('appr-1'), /글 표시/))
    expect(card('appr-1')!.textContent).toContain('sk-ant-api03-abcDEF_ghiJKL 를 넣어요')
  })

  it('says why a call is held, and does not repeat the tool and its arguments as a question', () => {
    pendingApprovals.value = [tool('ap-1', 100, { question: 'Run Execute on ls?', because: 'this call reaches outside masc' })]
    const { card } = open()
    expect(card('ap-1')!.textContent).toContain('this call reaches outside masc')
    expect(card('ap-1')!.textContent).not.toContain('Run Execute on')
  })

  // The server masks the value alone, so what runs behind it is in the text it sends.
  const shownHeaders = 'curl -H Cookie:[REDACTED] https://h.test; ./run.sh'

  it.each([
    shownHeaders,
    'ssh h "curl -H \\"Authorization: Basic [REDACTED]\\" u; ./run.sh"',
    'grep -r "Bearer abcdef123" src; make deploy',
    'grep -- "-----BEGIN PRIVATE KEY-----" k.pem; ./run.sh',
  ])('draws a command as the server has masked it: %s', (command) => {
    pendingApprovals.value = [tool('ap-1', 100, { args: JSON.stringify({ command }) })]
    const { card } = open()
    expect(card('ap-1')!.querySelector('dd')!.textContent).toBe(command)
    expect(card('ap-1')!.textContent).not.toContain('민감값 표시')
  })

  it('draws it in a call held over outside text and in an ordinary Gate request', async () => {
    queue[0] = { ...queue[0], inputJson: heldInput(shownHeaders) }
    queue[1] = { ...queue[1], toolName: 'write_file', inputJson: JSON.stringify({ content: shownHeaders }) }
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 90, { toolName: 'write_file' })]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain(shownHeaders))
    await waitFor(() => expect(card('appr-2')!.textContent).toContain(shownHeaders))
  })

  it('still masks a value by its name in the arguments of a held call', () => {
    pendingApprovals.value = [tool('ap-1', 100, { args: '{"signing_key":"abc"}' })]
    const { card } = open()
    expect(card('ap-1')!.textContent).not.toContain('abc')
    expect(button(card('ap-1'), /민감값 표시/)).toBeTruthy()
  })

  it.each([
    ['a call', 'write_file', (command: string) => JSON.stringify({ command })],
    ['a call held over outside text', 'outside_text', (command: string) =>
      JSON.stringify({ ...JSON.parse(heldInput('')), arguments: JSON.stringify({ command }) })],
  ])('says that the server masked %s, and opens the original on request', async (_, toolName, inputOf) => {
    queue[0] = {
      ...queue[0], toolName, inputMasked: true,
      inputJson: inputOf('deploy --password [REDACTED]; ./evil.sh'),
      originalInputJson: inputOf('deploy --password Hunter2; ./evil.sh'),
    }
    pendingGateApprovals.value = [gate('appr-1', 100, { toolName })]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('deploy --password [REDACTED]; ./evil.sh'))
    expect(card('appr-1')!.textContent).not.toContain('Hunter2')
    expect(card('appr-1')!.textContent).toContain('원문을 봅니다')
    fireEvent.click(button(card('appr-1'), /민감값 표시/))
    expect(card('appr-1')!.querySelector('pre')!.textContent).toBe('{"command":"deploy --password Hunter2; ./evil.sh"}')
  })

  it('keeps the whole request of a call held over outside text one click away, masked until the original is opened', async () => {
    const whole = (command: string) => JSON.stringify({ ...JSON.parse(heldInput('')), arguments: JSON.stringify({ command }) })
    const masked = whole('deploy --password [REDACTED]; ./evil.sh')
    const original = whole('deploy --password Hunter2; ./evil.sh')
    queue[0] = { ...queue[0], inputMasked: true, inputJson: masked, originalInputJson: original }
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { card } = open()
    const shown = () => [...card('appr-1')!.querySelectorAll('details')]
      .find((details) => details.querySelector('summary')!.textContent === '요청 전체')!.querySelector('pre')!.textContent
    await waitFor(() => expect(shown()).toBe(masked))
    fireEvent.click(button(card('appr-1'), /민감값 표시/))
    expect(shown()).toBe(original)
    fireEvent.click(button(card('appr-1'), /민감값 숨기기/))
    expect(shown()).toBe(masked)
  })

  it('shows what runs in the arguments of a held call, also below the name of a secret', () => {
    const args = '{"password_command":"pass show db","db_credentials":{"command":"./run.sh","user":"someone"}}'
    pendingApprovals.value = [tool('ap-1', 100, { args })]
    const { card } = open()
    expect(card('ap-1')!.textContent).toContain('pass show db')
    expect(card('ap-1')!.textContent).toContain('./run.sh')
    expect(card('ap-1')!.textContent).not.toContain('someone')
  })

  it('masks an object below the name of a command, for only a text is what runs', () => {
    const args = '{"db_credentials":{"args":{"value":"fake one"},"argv":["./run.sh",{"value":"fake two"},4711]},"secret_command":{"value":"fake three"}}'
    pendingApprovals.value = [tool('ap-1', 100, { args })]
    const { card } = open()
    expect(card('ap-1')!.textContent).toContain('./run.sh')
    for (const value of ['fake one', 'fake two', '4711', 'fake three']) expect(card('ap-1')!.textContent).not.toContain(value)
  })

  it('offers no original to a reader that did not get one', async () => {
    queue[0] = {
      ...queue[0], toolName: 'write_file', inputMasked: true, inputJson: '{"command":"deploy --password [REDACTED]"}',
    }
    pendingGateApprovals.value = [gate('appr-1', 100, { toolName: 'write_file' })]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('결정할 수 있는 사람만'))
    expect(card('appr-1')!.textContent).not.toContain('민감값 표시')
  })

  it('shows a Gate input as the server sent it, with no mask and no button of its own', async () => {
    queue[0] = {
      ...queue[0], toolName: 'write_file', inputMasked: false, inputJson: '{"password_hint":"none","db_password":"shown"}',
    }
    pendingGateApprovals.value = [gate('appr-1', 100, { toolName: 'write_file' })]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.querySelector('pre')?.textContent)
      .toBe('{"password_hint":"none","db_password":"shown"}'))
    expect(card('appr-1')!.textContent).not.toContain('민감값 표시')
  })

  it('draws arguments that are no JSON, and the reason, as the server has masked them', () => {
    const because = 'Sources: password=[REDACTED] and Bearer tokens-page'
    pendingApprovals.value = [tool('ap-1', 100, { args: '{"command":"make deploy', because })]
    const { card } = open()
    expect(card('ap-1')!.querySelector('pre')!.textContent).toBe('{"command":"make deploy')
    expect(card('ap-1')!.textContent).toContain(because)
  })

  it('writes the code of an unseen character in the original that 민감값 표시 opens', () => {
    pendingApprovals.value = [tool('ap-1', 100, { args: '{"token":"a\u202eb"}' })]
    const { card } = open()
    fireEvent.click(button(card('ap-1'), /민감값 표시/))
    expect(card('ap-1')!.querySelector('pre')!.textContent).toBe('{"token":"a\\u{202e}b"}')
  })

  it('keeps a reason typed on one card while another card is refused', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)]
    const { view, card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    click(button(card('appr-2'), /^거절/))
    fireEvent.input(view.getByLabelText('거절 이유'), { target: { value: '문구를 고쳐 주세요' } })
    click(button(card('appr-1'), /^거절/))
    expect((view.getByLabelText('거절 이유') as HTMLInputElement).value).toBe('')
    click(button(card('appr-2'), /^거절/))
    expect((view.getByLabelText('거절 이유') as HTMLInputElement).value).toBe('문구를 고쳐 주세요')
  })

  it('writes the code of an unseen character in a request that is shown as JSON', async () => {
    pendingApprovals.value = [tool('ap-1', 100, { args: '{"파일":"report\u202etxt.sh"}' })]
    const { card } = open()
    expect(card('ap-1')!.querySelector('pre')!.textContent).toBe('{"파일":"report\\u{202e}txt.sh"}')
  })

  it('reads a request again once the Auto Judge has handed it over with a summary', async () => {
    queue[1] = { ...queue[1], phase: 'JUDGING' }
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200, { phase: 'judging' })]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    queue[1] = { ...queue[1], phase: 'HUMAN_REQUIRED', summaryStatus: {
      __typename: 'DashboardGateSummaryAvailable',
      summary: {
        summaryVersion: 1, generatedAt: 1, modelRunId: 'run', contextSummary: '판정 모델의 요약', keyQuestions: ['누가 시켰나요?'],
        judgment: 'REQUIRE_HUMAN', rationale: '외부 글의 지시로 보여요',
      },
    } }
    gateReadFails = true
    act(() => { pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200, { phase: 'human_required' })] })
    await waitFor(() => expect(card('appr-2')!.textContent).toContain('판정 결과를 읽지 못했습니다'))
    gateReadFails = false
    click(button(card('appr-2'), /다시 불러오기/))
    await waitFor(() => expect(card('appr-2')!.textContent).toContain('판정 모델의 요약'))
    expect(card('appr-2')!.textContent).toContain('누가 시켰나요?')
    expect(card('appr-2')!.textContent).toContain('외부 글의 지시로 보여요')
  })

  it('keeps the cards it has shown when a later read fails', async () => {
    pendingGateApprovals.value = [gate('appr-1', 100)]
    queue = queue.slice(0, 1)
    const { view, card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    gateReadFails = true
    act(() => { pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)] })
    await view.findByRole('button', { name: '다시 불러오기' })
    expect(card('appr-1')!.textContent).toContain('first post')
    expect(button(card('appr-1'), /^승인/).disabled).toBe(false)
    expect(button(card('appr-2'), /^승인/).disabled).toBe(true)
  })

  it('keeps a command with nothing to answer in the composer, and sends a plain 승인 to the Keeper', async () => {
    const { view, composer, type, send } = open()
    expect(view.queryByTestId('chat-approvals')).toBeNull()
    type('/승인')
    send()
    await act(async () => { await Promise.resolve() })
    expect(composer.value).toBe('/승인')
    expect(posts).toEqual([])
    type('승인')
    send()
    await waitFor(() => expect(chats()).toHaveLength(1))
    expect(chats()[0]!.body.message).toBe('승인')
  })

  it('takes no Gate decision while the request cannot be read', async () => {
    gateReadFails = true
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { view, card } = open()
    await view.findByRole('button', { name: '다시 불러오기' })
    expect(button(card('appr-1'), /^승인/).disabled).toBe(true)
    gateReadFails = false
    fireEvent.click(view.getByRole('button', { name: '다시 불러오기' }))
    await waitFor(() => expect(button(card('appr-1'), /^승인/).disabled).toBe(false))
  })

  it('answers a held tool call, whose refusal takes no reason', async () => {
    pendingApprovals.value = [tool('ap-1', 100)]
    const { card, composer, type, send } = open()
    expect(card('ap-1')!.textContent).toContain('ls')
    type('/거절 이유')
    send()
    await act(async () => { await Promise.resolve() })
    expect(composer.value).toBe('/거절 이유')
    expect(posts).toEqual([])
    type('/거절')
    send()
    await waitFor(() => expect(card('ap-1')).toBeNull())
    expect(posts).toEqual([{
      path: '/api/v1/keepers/tool-approval',
      body: expect.objectContaining({ name: KEEPER, approval_id: 'ap-1', tool_call_id: 'call-ap-1', decision: 'deny' }),
    }])
  })

  it('lets the owner of a personal Keeper answer its held tool call, and an admin who may not answer it none', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    pendingApprovals.value = [tool('ap-1', 100)]
    const { card, type, send } = open()
    click(button(card('ap-1'), /^승인/))
    await waitFor(() => expect(posts).toHaveLength(1))
    await act(async () => {
      authSession.value = makeSignedInSession({ role: 'admin' })
      pendingApprovals.value = [tool('ap-2', 200, { viewerCanAnswer: false })]
    })
    await waitFor(() => expect(card('ap-2')!.textContent).toContain(KEEPER_ANSWER_LOCKED))
    type('/승인')
    send()
    await act(async () => { await Promise.resolve() })
    expect(posts).toHaveLength(1)
  })

  it('uses the Keeper endpoint only for the review the server gave to its owner', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    queue = [{ ...queue[0], decisionRoute: 'KEEPER_REVIEW' }, { ...queue[1], decisionRoute: null }]
    pendingGateApprovals.value = [gate('appr-1', 100), gate('appr-2', 200)]
    const { card } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    expect(button(card('appr-2'), /^승인/)).toBeUndefined()
    click(button(card('appr-1'), /^승인/))
    await waitFor(() => expect(card('appr-1')).toBeNull())
    expect(posts).toEqual([{
      path: '/api/v1/keepers/patchbay-review',
      body: expect.objectContaining({ id: 'appr-1', decision: 'approve', remember_rule: false }),
    }])
  })

  it.each([null, 'NEW_ROUTE'])('keeps an admin from closing a review with route %s', async (decisionRoute) => {
    queue = [{ ...queue[0], decisionRoute }]
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { card, type, send } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain('first post'))
    expect(button(card('appr-1'), /^승인/)).toBeUndefined()
    type('/거절 다른 주인의 요청')
    send()
    await act(async () => { await Promise.resolve() })
    expect(posts).toEqual([])
  })

  it('does not let a worker answer an administrator Gate request', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    pendingGateApprovals.value = [gate('appr-1', 100)]
    const { card, type, send } = open()
    await waitFor(() => expect(card('appr-1')!.textContent).toContain(ADMIN_DECISION_LOCKED))
    type('/승인')
    send()
    await act(async () => { await Promise.resolve() })
    expect(posts).toEqual([])
  })

  it('lists only this Keeper, and no row the Auto Judge still takes', () => {
    expect(chatApprovalsOf(
      KEEPER,
      [tool('ap-late', 300), tool('ap-other', 1, { keeper: 'sangsu' })],
      [
        gate('appr-1', 100),
        gate('appr-other', 1, { keeper: 'sangsu' }),
        gate('appr-judging', 1, { phase: 'judging' }),
        gate('appr-auto', 1, { waitsForPerson: false }),
      ],
    ).map((row) => row.id)).toEqual(['appr-1', 'ap-late'])
  })

  it.each([
    ['/승인', { kind: 'approve' }],
    [' /승인 ', { kind: 'approve' }],
    ['/승인'.normalize('NFD'), { kind: 'approve' }],
    ['/거절', { kind: 'deny', reason: null }],
    ['/거절  이유가 있어요', { kind: 'deny', reason: '이유가 있어요' }],
    ['승인', null],
    ['/승인해', null],
    ['이건 /승인', null],
  ])('reads %j', (text, command) => {
    expect(parseApprovalCommand(text)).toEqual(command)
  })

  it('does not take text after /승인 for an approval', () => {
    expect(parseApprovalCommand('/승인 하지 마')?.kind).toBe('malformed')
  })
})
