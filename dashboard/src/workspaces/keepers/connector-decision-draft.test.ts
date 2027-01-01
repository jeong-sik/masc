import { toolReceipt } from '../../test-support/keeper-decision'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { mutationOutbox } from '../../core/mutation-outbox'
import { resetObserverStateForTests } from '../../core/observer'
import { html } from '../../lib/html'
import { toolDecisionTarget } from '../../shell/inbox-decisions'
import { resetShellStateForTests, submitInboxToolApproval } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { answerReceipt } from '../../test-support/keeper-answer'
import { sendAskAnswer } from '../work/ask-answer'
import { askTarget } from '../../api/keeper-asks'
import { DecisionPanel } from './connector-decision-panel'
import { useTimelineDecisions } from './connector-decision-read'
import { TimelineColumns, type TimeScale } from './connector-timeline-columns'
import type { TimelineDecision } from './connector-decision-model'

const readers = new Set(['studio'])
function Gate({ layout }: { layout: 'stream' | 'hidden' | TimeScale }) {
  const controls = useTimelineDecisions(readers, false)
  const card = (row: TimelineDecision) => html`<${DecisionPanel} key=${row.id} row=${row} controls=${controls} />`
  return html`<div>
    <button type="button" disabled=${controls.pending} onClick=${controls.refresh}>새로고침</button>
    ${controls.feedback && html`<span role="status">${controls.feedback.message}</span>`}
    ${layout === 'hidden' ? null : layout === 'stream' ? controls.rows.map(card)
      : html`<${TimelineColumns} rows=${controls.rows} all=${controls.rows} selection=${readers}
         mode="service" scale=${layout} render=${card} mark=${() => null} more=${null} revealThrough=${vi.fn()} onKeeper=${vi.fn()} onProvider=${vi.fn()} />`}
  </div>`
}

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetShellStateForTests()
  resetObserverStateForTests()
  resetAuthStateForTests()
  mutationOutbox.clearAll()
})

it('retains a Gate rejection draft across layouts, filters and ambiguous sends, scoped to a single revision', async () => {
  authSession.value = makeSignedInSession()
  const pending = {
    decision_route: 'DASHBOARD_GATE', waits_for_person: true,
    id: 'req', keeper_name: 'studio', tool_name: 'write', input_hash: 'c'.repeat(64), sequence: 3,
    requested_at: 810, waiting_s: 30, turn_id: null, task_id: null, goal_id: null, phase: 'queued',
    exact_attempt: { state: 'unbound' }, summary_status: 'not_requested', cable_handover: null, summary_attempt_disposition: { code: 'ready' },
    origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
    continuation_channel: { kind: 'keeper', keeper_name: 'studio' }, input: {}, input_preview: '{}', input_masked: false, original_input: null,
  }
  const submissions: unknown[] = []
  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
    if (url.pathname === '/api/v1/connector-inputs') return Response.json({ pending: [] })
    if (url.pathname === '/api/v1/external-activity/gate') return Response.json({
      identity_operations: [], approval_queue: [pending], recent_resolved: [],
      recent_resolved_page: { returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false },
    })
    if (url.pathname === '/api/v1/dashboard/gate/resolve') {
      submissions.push(JSON.parse(String(init?.body)))
      if (submissions.length === 1) return Response.json({ ok: false })
      return Response.json({
        ok: true, id: pending.id, decision: 'reject', rule_id: null, rule_expires_at: null,
        audit_receipts: [{ event: 'resolved', recorded: false, stage: 'append', detail: 'disk unavailable' }],
      })
    }
    if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') return Response.json({
      data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 0, olderByKeeper: [], asks: [] } },
    })
    return Response.json({ data: { keeperToolApprovals: [] } })
  }))

  const view = render(html`<${Gate} layout="stream" />`)
  const input = () => view.getByRole('textbox') as HTMLInputElement
  const reject = () => fireEvent.click(view.getByRole('button', { name: '거절' }))
  const refresh = () => fireEvent.click(view.getByRole('button', { name: '새로고침' }))
  const ready = () => waitFor(() => expect(view.getByRole('button', { name: '새로고침' }).hasAttribute('disabled')).toBe(false))
  await ready()
  fireEvent.change(input(), { target: { value: '첫 요청' } })
  view.rerender(html`<${Gate} layout="minute" />`)
  expect(input().value).toBe('첫 요청')
  view.rerender(html`<${Gate} layout="hour" />`)
  expect(input().value).toBe('첫 요청')
  view.rerender(html`<${Gate} layout="hidden" />`)
  expect(view.queryByRole('textbox')).toBeNull()
  view.rerender(html`<${Gate} layout="stream" />`)
  expect(input().value).toBe('첫 요청')
  pending.sequence++
  refresh()
  await ready()
  expect(input().value).toBe('')
  fireEvent.change(input(), { target: { value: '수정 요청' } })
  reject()
  await view.findByRole('status')
  await ready()
  expect(input().value).toBe('수정 요청')
  reject()
  await waitFor(() => expect(input().value).toBe(''))
  expect(submissions).toEqual(Array(2).fill({ id: 'req', decision: 'reject', reason: '수정 요청', remember_rule: false }))
})

it.each(['gateway timeout', 'gone in timeline', 'gone in inbox'])('holds the other screen through a failed read (%s)', async scenario => {
  authSession.value = makeSignedInSession()
  let approvalPostCalls = 0
  let approvalsReadFail = false
  let refreshes = 0
  let failRead!: () => void
  const paused = new Promise<void>(resolve => { failRead = resolve })
  let nextPostSucceeds = false
  const waitRow = {
    approvalId: 'ap-1',
    toolCallId: 'tc-1',
    keeperName: 'studio',
    tool: 'write',
    args: '{}',
    question: 'Write file?',
    because: '',
    askedAt: 700,
    timeoutSec: 60,
    pushedToOperator: true,
    viewerCanAnswer: true,
  }
  const targetId = toolDecisionTarget({
    keeper: waitRow.keeperName,
    toolCallId: waitRow.toolCallId,
    approvalId: waitRow.approvalId,
    revision: `${waitRow.approvalId}:${waitRow.askedAt}`,
  })

  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
    if (url.pathname === '/api/v1/connector-inputs') return Response.json({ pending: [] })
    if (url.pathname === '/api/v1/external-activity/gate') {
      return Response.json({
        identity_operations: [],
        approval_queue: [],
        recent_resolved: [],
        recent_resolved_page: { returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false },
      })
    }
    if (url.pathname === '/api/v1/external-activity/decisions') {
      return Response.json({ schema: 'masc.tool_decisions.v1', entries: [], next: null })
    }
    if (url.pathname === '/api/v1/keepers/tool-approval') {
      approvalPostCalls += 1
      if (!nextPostSucceeds && scenario === 'gateway timeout') {
        return Response.json({ error: 'gateway timeout' }, { status: 502 })
      }
      return Response.json(toolReceipt(JSON.parse(String(init?.body)), nextPostSucceeds ? 'settled' : 'gone'))
    }
    if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') {
      return Response.json({
        data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 0, olderByKeeper: [], asks: [] } },
      })
    }
    if (url.searchParams.get('operationName') === 'KeeperToolApprovalsQuery') {
      if (approvalsReadFail) {
        refreshes++
        await paused
        return Response.json({ error: 'unavailable' }, { status: 503 })
      }
      return Response.json({ data: { keeperToolApprovals: [waitRow] } })
    }
    return Response.json({ data: {} })
  }))

  const view = render(html`<${Gate} layout="stream" />`)
  const approve = () => view.getByRole('button', { name: '이번만 승인' })
  const refresh = () => view.getByRole('button', { name: '새로고침' })
  const ready = () => waitFor(() => expect(refresh().hasAttribute('disabled')).toBe(false))
  await ready()

  const inbox = () => submitInboxToolApproval({
    approvalId: waitRow.approvalId,
    toolCallId: waitRow.toolCallId,
    keeper: waitRow.keeperName,
    tool: waitRow.tool,
    argsPreview: waitRow.args,
    question: waitRow.question,
    because: null,
    askedAt: waitRow.askedAt,
    timeoutSec: waitRow.timeoutSec,
    revision: `${waitRow.approvalId}:${waitRow.askedAt}`,
    viewerCanAnswer: true,
  }, 'deny')
  approvalsReadFail = true
  try {
    if (scenario === 'gone in inbox') {
      const result = await inbox()
      expect(result).toMatchObject({ ok: false, message: expect.stringContaining('대기 중인 호출이 없어') })
      await waitFor(() => expect(refreshes).toBeGreaterThan(0))
      fireEvent.click(approve())
      await view.findByRole('status')
    } else {
      fireEvent.click(approve())
      const status = await view.findByRole('status')
      if (scenario === 'gone in timeline') expect(status.textContent).toContain('대기 중인 호출이 없어')
      await waitFor(() => expect(refreshes).toBeGreaterThan(0))
      expect((await inbox()).ok).toBe(false)
    }
    expect(approvalPostCalls).toBe(1)
    expect(mutationOutbox.isTargetReconciling('approval', targetId)).toBe(true)
  } finally {
    failRead()
  }
  await ready()
  expect(mutationOutbox.isTargetReconciling('approval', targetId)).toBe(true)
  expect((await inbox()).ok).toBe(false)
  expect(approvalPostCalls).toBe(1)

  // An authoritative post-write refresh reconciles the lock and permits an explicit retry.
  approvalsReadFail = false
  nextPostSucceeds = true
  fireEvent.click(refresh())
  await ready()
  expect(mutationOutbox.isTargetReconciling('approval', targetId)).toBe(false)

  fireEvent.click(approve())
  await waitFor(() => expect(view.getByRole('status').textContent).toContain('승인했습니다'))
  expect(approvalPostCalls).toBe(2)
})

it('routes connector timeline ask answers through mutationOutbox and shares reconciling locks with Inbox', async () => {
  authSession.value = makeSignedInSession()
  let askPostCalls = 0
  let nextAskPost: 'uncertain' | 'refused' | 'success' = 'uncertain'
  let asksReadFail = false
  const askRow = {
    id: 'ask-node-1',
    askId: 'ask-99',
    viewerCanAnswer: true,
    keeperName: 'studio',
    askedAt: 400,
    taskId: null,
    goalId: null,
    context: null,
    returnsTo: null,
    questions: [{
      questionId: 'q1',
      header: '확인',
      prompt: '진행할까요?',
      mode: 'SINGLE',
      freeText: { allowed: true, hint: null },
      choices: [],
    }],
    resolution: { __typename: 'KeeperAskOpen', open: true },
  }

  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
    if (url.pathname === '/api/v1/connector-inputs') return Response.json({ pending: [] })
    if (url.pathname === '/api/v1/external-activity/gate') {
      return Response.json({
        identity_operations: [],
        approval_queue: [],
        recent_resolved: [],
        recent_resolved_page: { returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false },
      })
    }
    if (url.pathname === '/api/v1/external-activity/decisions') {
      return Response.json({ schema: 'masc.tool_decisions.v1', entries: [], next: null })
    }
    if (url.pathname === '/api/v1/keepers/ask-answer') {
      askPostCalls += 1
      if (nextAskPost === 'refused') {
        return Response.json({ ask_id: 'ask-99', recorded: false, error: 'unavailable' }, { status: 500 })
      }
      if (nextAskPost === 'uncertain') {
        return Response.json({ error: 'upstream lost' }, { status: 502 })
      }
      return Response.json(answerReceipt(JSON.parse(String(init?.body))))
    }
    if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') {
      if (asksReadFail) return Response.json({ error: 'unavailable' }, { status: 503 })
      return Response.json({
        data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 1, olderByKeeper: [], asks: [askRow] } },
      })
    }
    return Response.json({ data: { keeperToolApprovals: [] } })
  }))

  const view = render(html`<${Gate} layout="stream" />`)
  const refresh = () => view.getByRole('button', { name: '새로고침' })
  const ready = () => waitFor(() => expect(refresh().hasAttribute('disabled')).toBe(false))
  await ready()

  // Simulate an ambiguous Inbox sendAskAnswer leaving `ask-99` reconciling in the shared outbox.
  const inboxOutcome = await sendAskAnswer(
    { askId: 'ask-99', keeper: 'studio' },
    [{ question_id: 'q1', response: { kind: 'wrote', text: '네' } }],
  )
  expect(inboxOutcome.kind).toBe('unsure')
  expect(askPostCalls).toBe(1)
  expect(mutationOutbox.isTargetReconciling('approval', askTarget({ keeper: 'studio', askId: 'ask-99' }))).toBe(true)

  // Attempting to submit from Connector Timeline before an authoritative refresh MUST send 0 POSTs.
  asksReadFail = true
  fireEvent.change(view.getByRole('textbox'), { target: { value: '진행합니다' } })
  fireEvent.click(view.getByRole('button', { name: '답변 보내기' }))
  const status = await view.findByRole('status')
  expect(status.textContent).toContain('확인하는 중입니다')
  expect(askPostCalls).toBe(1)
  await ready()

  const otherAnswer = () => sendAskAnswer(
    { askId: 'ask-99', keeper: 'other' },
    [{ question_id: 'q1', response: { kind: 'wrote', text: '네' } }],
  )
  expect((await otherAnswer()).kind).toBe('unsure')
  expect(askPostCalls).toBe(2)
  // The timeline read covers only studio, not another Keeper's namesake.
  asksReadFail = false
  nextAskPost = 'refused'
  fireEvent.click(refresh())
  await ready()
  expect(mutationOutbox.isTargetReconciling('approval', askTarget({ keeper: 'studio', askId: 'ask-99' }))).toBe(false)
  expect(mutationOutbox.isTargetReconciling('approval', askTarget({ keeper: 'other', askId: 'ask-99' }))).toBe(true)
  await otherAnswer()
  expect(askPostCalls).toBe(2)

  fireEvent.click(view.getByRole('button', { name: '답변 보내기' }))
  await waitFor(() => expect(view.getByRole('status').textContent).toContain('답변 제출 실패'))
  await ready()
  expect(askPostCalls).toBe(3)
  expect(view.getByRole('textbox')).toHaveProperty('value', '진행합니다')
  expect(mutationOutbox.isTargetReconciling('approval', askTarget({ keeper: 'studio', askId: 'ask-99' }))).toBe(false)

  nextAskPost = 'success'
  fireEvent.click(view.getByRole('button', { name: '답변 보내기' }))
  await waitFor(() => expect(view.getByRole('status').textContent).toContain('답변이 기록되었습니다'))
  expect(askPostCalls).toBe(4)
})

it('only reopens a pending Gate row in this Keeper selection and never a mode from queue reads', async () => {
  authSession.value = makeSignedInSession()
  const pending = {
    decision_route: 'DASHBOARD_GATE', waits_for_person: true,
    id: 'gate-null-q', keeper_name: 'studio', tool_name: 'write', input_hash: 'c'.repeat(64), sequence: 3,
    requested_at: 810, waiting_s: 30, turn_id: null, task_id: null, goal_id: null, phase: 'queued',
    exact_attempt: { state: 'unbound' }, summary_status: 'not_requested', cable_handover: null, summary_attempt_disposition: { code: 'ready' },
    origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
    continuation_channel: { kind: 'keeper', keeper_name: 'studio' }, input: {}, input_preview: '{}', input_masked: false, original_input: null,
  }
  let queue: typeof pending[] | null = null
  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL) => {
    const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
    if (url.pathname === '/api/v1/connector-inputs') return Response.json({ pending: [] })
    if (url.pathname === '/api/v1/external-activity/gate') {
      return Response.json({
        identity_operations: [],
        approval_queue: queue,
        recent_resolved: [],
        recent_resolved_page: { returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false },
      })
    }
    if (url.pathname === '/api/v1/external-activity/decisions') {
      return Response.json({ schema: 'masc.tool_decisions.v1', entries: [], next: null })
    }
    if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') {
      return Response.json({
        data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 0, olderByKeeper: [], asks: [] } },
      })
    }
    return Response.json({ data: { keeperToolApprovals: [] } })
  }))

  await mutationOutbox.submit(
    { domain: 'approval', actionKind: 'gate_resolve', targetId: 'gate-null-q', payload: { decision: 'approve' } },
    async () => ({ ok: false, error: { kind: 'network', status: null, code: 'offline', message: 'offline', retryable: true } }),
  )
  await mutationOutbox.submit(
    { domain: 'approval', actionKind: 'gate_mode', targetId: 'workspace', payload: { mode: 'manual' } },
    async () => ({ ok: false, error: { kind: 'network', status: null, code: 'offline', message: 'offline', retryable: true } }),
  )

  const view = render(html`<${Gate} layout="stream" />`)
  const refresh = () => view.getByRole('button', { name: '새로고침' })
  const ready = () => waitFor(() => expect(refresh().hasAttribute('disabled')).toBe(false))
  await ready()

  // HTTP 200 with approval_queue: null MUST NOT unlock gate_resolve or gate_mode.
  expect(mutationOutbox.isTargetReconciling('approval', 'gate-null-q')).toBe(true)
  expect(mutationOutbox.isTargetReconciling('approval', 'workspace')).toBe(true)

  for (const rows of [[], [{ ...pending, keeper_name: 'outside-selection' }]]) {
    queue = rows
    fireEvent.click(refresh())
    await ready()
    expect(mutationOutbox.isTargetReconciling('approval', pending.id)).toBe(true)
  }
  queue = [pending]
  fireEvent.click(refresh())
  await ready()
  expect(mutationOutbox.isTargetReconciling('approval', 'gate-null-q')).toBe(false)
  expect(mutationOutbox.isTargetReconciling('approval', 'workspace')).toBe(true)
})
