import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { html } from '../../lib/html'
import { entityPath, ROUTE } from '../../routes/paths'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { DecisionPanel } from './connector-decision-panel'
import { useTimelineDecisions } from './connector-decision-read'

const readers = new Set(['studio'])
const request = {
  id: 'gate-1', keeper_name: 'studio', tool_name: 'publish', input_hash: 'b'.repeat(64), sequence: 1,
  requested_at: 800, waiting_s: 30, turn_id: null, task_id: null, goal_id: null, phase: 'queued',
  exact_attempt: { state: 'unbound' }, summary_status: 'not_requested', summary_attempt_disposition: { code: 'ready' },
  origin: { source: { kind: 'no_admitted_source' }, turn_ref: null },
  continuation_channel: { kind: 'keeper', keeper_name: 'studio' },
}

function mountCards({ queue = [], input = '{}', owners = readers, personal = false, role = 'admin', asks = [], approvals = [] }: {
  queue?: unknown[]
  input?: string
  owners?: ReadonlySet<string>
  personal?: boolean
  role?: 'worker' | 'admin'
  asks?: unknown[]
  approvals?: unknown[]
}) {
  const paths: string[] = []
  const gate = JSON.stringify({
    approval_queue: queue, approval_queue_state: { state: 'ready' },
    recent_resolved: [], recent_resolved_state: { state: 'ready' },
    recent_resolved_page: {
      returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false,
    },
    approval_rules: [], approval_rules_state: { state: 'ready' },
    hitl: {
      gate_mode: { mode: 'manual', configured: true, state: 'ready' },
      external_gate_mode: { mode: 'manual', configured: false, state: 'ready' },
      judge_lane: { status: 'available', lane_id: 'gate-judge', slots: ['judge'] },
    },
  }).replace('"RAW_INPUT"', () => input)
  authSession.value = makeSignedInSession({ role })
  vi.stubGlobal('fetch', vi.fn(async (path: RequestInfo | URL) => {
    const url = new URL(path instanceof Request ? path.url : String(path), 'http://localhost')
    paths.push(url.pathname + url.search)
    if (url.pathname === '/api/v1/external-activity/gate' || url.pathname === '/api/v1/external-activity/mine/gate') {
      return new Response(gate, { headers: { 'Content-Type': 'application/json' } })
    }
    if (url.pathname === '/api/v1/dashboard/gate/resolve') return Response.json({
      ok: true, id: request.id, decision: 'approve', rule_id: null, rule_expires_at: null,
      audit_receipts: [{ event: 'resolved', recorded: true }],
    })
    if (url.pathname === '/api/v1/keepers/tool-approval') return Response.json({
      decision: 'approve', settled: false, remembered: false,
    })
    if (url.searchParams.get('operationName') === 'ConnectorQuestionsQuery') return Response.json({
      data: { keeperAsks: { __typename: 'KeeperAsksList', returned: asks.length, asks } },
    })
    return Response.json({ data: { keeperToolApprovals: approvals } })
  }))
  function Cards() {
    const controls = useTimelineDecisions(owners, personal)
    return html`<div>
      ${controls.rows.map(row => html`<article key=${row.id} aria-label=${row.requestId}>
        <${DecisionPanel} row=${row} controls=${controls} />
      </article>`)}
      ${controls.incomplete && html`<span role="alert">일부 기록 누락</span>`}
      ${controls.feedback && html`<span role="status">${controls.feedback.message}</span>`}
      ${controls.reads.map(r => html`<span key=${r.label}>${r.page?.coverage}</span>`)}
      <button type="button" disabled=${controls.pending} onClick=${controls.refresh}>다시 읽기</button>
    </div>`
  }
  return { ...render(html`<${Cards} />`), paths }
}

describe('connector timeline Gate decisions', () => {
  afterEach(() => {
    cleanup()
    resetShellStateForTests()
    vi.unstubAllGlobals()
    resetObserverStateForTests()
    resetAuthStateForTests()
  })

  it('displays the complete submitted input masked in place and reveals its exact JSON only on request', async () => {
    const input = `{"body":"${'x'.repeat(220)}", "id":9223372036854775807, "id":2, "password":"sensitive", "target":"release"}`
    const view = mountCards({ queue: [{ ...request, input: 'RAW_INPUT', input_preview: input.slice(0, 200) }], input })
    const card = within(await view.findByRole('article', { name: request.id }))
    expect(view.paths).toContain('/api/v1/external-activity/gate')
    const preview = card.getByTestId('ct-tool-args').querySelector('pre')!
    expect(preview.textContent).toBe(input.replace('sensitive', '[REDACTED]'))
    expect(view.container.textContent).not.toContain('sensitive')
    fireEvent.click(card.getByRole('button', { name: '민감값 표시' }))
    expect(preview.textContent).toBe(input)
    fireEvent.click(card.getByRole('button', { name: '민감값 숨기기' }))
    expect(view.container.textContent).not.toContain('sensitive')
  })

  it('offers human decisions for queued manual requests and leaves judging requests read-only', async () => {
    const pending = { ...request, input: {}, input_preview: '{}' }
    const view = mountCards({ queue: [pending, { ...pending, id: 'gate-2', phase: 'judging', summary_status: 'pending' }] })
    const manual = within(await view.findByRole('article', { name: request.id }))
    expect(manual.getByRole('button', { name: '이번만 승인' }).hasAttribute('disabled')).toBe(false)
    expect(manual.getByRole('textbox')).toBeTruthy()
    const judging = within(view.getByRole('article', { name: 'gate-2' }))
    expect(judging.queryByRole('button', { name: '이번만 승인' })).toBeNull()
    expect(judging.queryByRole('textbox')).toBeNull()
  })

  it('never approves a row with only a preview or no input', async () => {
    const view = mountCards({ queue: [request, { ...request, id: 'gate-2', input_preview: '{}' }] })
    await view.findByRole('alert')
    expect(view.getByRole('article', { name: request.id })).toBeTruthy()
    expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
  })

  it.each(['admin', 'worker'] as const)('keeps %s personal reads and refreshes scoped to the account', async role => {
    const pending = role === 'admin' ? { ...request, input: {}, input_preview: '{}' } : request
    const view = mountCards({ role, personal: true, queue: [pending, { ...pending, keeper_name: 'other', id: 'hidden' }] })
    await view.findByRole('article', { name: request.id })
    expect(view.queryByRole('article', { name: 'hidden' })).toBeNull()
    if (role === 'admin') {
      fireEvent.click(view.getByRole('button', { name: '이번만 승인' }))
      await view.findByRole('status')
    } else {
      expect(view.queryByRole('button', { name: '이번만 승인' })).toBeNull()
      const refresh = view.getByRole('button', { name: '다시 읽기' })
      await waitFor(() => expect(refresh.hasAttribute('disabled')).toBe(false))
      fireEvent.click(refresh)
    }
    await waitFor(() => expect(view.paths).toContain('/api/v1/external-activity/mine/gate?force=1'))
    expect(view.paths).toContain('/api/v1/external-activity/mine/gate')
    expect(view.paths.map(path => path.split('?')[0])).not.toContain('/api/v1/dashboard/gate')
    expect(view.paths.map(path => path.split('?')[0])).not.toContain('/api/v1/external-activity/gate')
  })

  it('sends no decision reads for an empty Keeper roster', async () => {
    const view = mountCards({ owners: new Set(), personal: true })
    await waitFor(() => expect(view.getByRole('button').hasAttribute('disabled')).toBe(false))
    expect(view.paths).toEqual([])
  })

  it('distinguishes a tool decision without a waiting call and discloses the pending-only list', async () => {
    const view = mountCards({ approvals: [{
      id: 'tool:1', approvalId: 'a1', keeper: 'studio', tool: 'write', toolCallId: 't1',
      args: '{}', question: 'Proceed?', because: '', askedAt: 700, timeoutSec: 60,
    }] })
    fireEvent.click(await view.findByRole('button', { name: '이번만 승인' }))
    expect((await view.findByRole('status')).textContent).toContain('대기 중인 호출이 없어')
    expect(view.getByText(/도구 승인 · 현재 응답을 기다리는 요청만/)).toBeTruthy()
  })

  it('links an open AskUser to its own Inbox question', async () => {
    const askId = 'ask123'
    const view = mountCards({ asks: [{
      askId, keeper: 'studio', context: null, taskId: null, goalId: null, askedAt: 400,
      questions: [{ questionId: 'q1', header: '의견', prompt: '의견을 남겨 주세요.', mode: 'SINGLE',
        freeText: { allowed: true, hint: null }, choices: [] }],
      resolution: { __typename: 'KeeperAskOpen', open: true },
    }] })
    expect((await view.findByRole('link', { name: 'Inbox' })).getAttribute('href')).toBe('#' + entityPath(ROUTE.workInbox, askId))
  })
})
