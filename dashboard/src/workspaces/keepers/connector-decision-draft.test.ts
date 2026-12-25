import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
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
  resetObserverStateForTests()
  resetAuthStateForTests()
})

it('retains a Gate rejection draft across layouts, filters and ambiguous sends, scoped to a single revision', async () => {
  authSession.value = makeSignedInSession()
  const pending = {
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
      approval_queue: [pending], approval_queue_state: { state: 'ready' },
      recent_resolved: [], recent_resolved_state: { state: 'ready' },
      recent_resolved_page: { returned: 0, matched: 0, limit: 20, window_minutes: 1440, truncated: false, scan_exhausted: false },
      approval_rules: [], approval_rules_state: { state: 'ready' },
      hitl: {
        gate_mode: { mode: 'manual', configured: true, state: 'ready' },
        external_gate_mode: { mode: 'manual', configured: false, state: 'ready' },
        judge_lane: { status: 'available', lane_id: 'gate-judge', slots: ['judge'] },
      },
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
      data: { keeperAsks: { __typename: 'KeeperAsksList', returned: 0, asks: [] } },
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
