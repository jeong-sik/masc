import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { decodeActivitySummary, type ActivitySummary } from './activity-summary-api'
import { ActivitySummaryPanel, presetRange } from './activity-summary'
import { ConnectorTimeline } from './connector-timeline'

afterEach(cleanup)

// What the server writes (Keeper_activity_summary_json.to_json).
const wire = {
  keeper: 'alpha',
  from: 1000,
  until: 4600,
  calls: 5,
  calls_outside_turns: 1,
  truncated: false,
  ledger_from: 900,
  turns: [
    {
      trace_id: 'trace-1', turn: 7, opened_at: 1001, first_call_at: 1002, last_call_at: 1010,
      ended: 'closed', outcome: 'errored',
      tools: [{ tool: 'jira_search', calls: 3, repeated: 2, failed: 1 }],
    },
    {
      trace_id: 'trace-1', turn: 8, opened_at: null, first_call_at: 2000, last_call_at: 2001,
      ended: 'not_in_log', outcome: null,
      tools: [{ tool: 'read', calls: 1, repeated: 0, failed: 0 }],
    },
  ],
  attention: [
    { kind: 'ended_not_completed', trace_id: 'trace-1', turn: 7, outcome: 'errored', calls: 3 },
    { kind: 'repeated_calls', calls: 2, turns: 1 },
    { kind: 'failed_calls', failure_class: null, calls: 1 },
  ],
}

describe('decodeActivitySummary', () => {
  it('reads every field the server writes', () => {
    const summary = decodeActivitySummary(wire, 'alpha')
    expect(summary.callsOutsideTurns).toBe(1)
    expect(summary.ledgerFrom).toBe(900)
    expect(summary.turns[0]?.ended).toEqual({ kind: 'closed', outcome: 'errored' })
    expect(summary.turns[1]?.ended).toEqual({ kind: 'not_in_log' })
    expect(summary.turns[1]?.openedAt).toBeNull()
    expect(summary.attention).toEqual([
      { kind: 'ended_not_completed', turn: { traceId: 'trace-1', turn: 7 }, outcome: 'errored', calls: 3 },
      { kind: 'repeated_calls', calls: 2, turns: 1 },
      { kind: 'failed_calls', failureClass: null, calls: 1 },
    ])
  })

  it.each([
    ['another Keeper', { ...wire, keeper: 'beta' }],
    ['an unknown turn outcome', { ...wire, turns: [{ ...wire.turns[0], outcome: 'finished' }] }],
    ['an open turn with an outcome', { ...wire, turns: [{ ...wire.turns[0], ended: 'open' }] }],
    ['an unknown end', { ...wire, turns: [{ ...wire.turns[0], ended: 'gone' }] }],
    ['an unknown failure class', { ...wire, attention: [{ kind: 'failed_calls', failure_class: 'timeout', calls: 1 }] }],
    ['an unknown attention', { ...wire, attention: [{ kind: 'slow_calls', calls: 1 }] }],
    ['a negative count', { ...wire, calls: -1 }],
    ['a missing list', { ...wire, turns: undefined }],
  ])('refuses %s', (_name, raw) => {
    expect(() => decodeActivitySummary(raw, 'alpha')).toThrow()
  })
})

function summary(keeper: string, overrides: Partial<ActivitySummary> = {}): ActivitySummary {
  return { ...decodeActivitySummary({ ...wire, keeper }, keeper), ...overrides }
}

const now = () => 4600 * 1000

describe('ActivitySummaryPanel', () => {
  it('orders Keepers by calls and what to look at across them', async () => {
    const read = vi.fn(async (keeper: string) => keeper === 'gamma'
      ? err({ kind: 'network' as const, message: 'timeout', retryable: true, status: null, code: null })
      : ok(keeper === 'alpha'
        ? summary('alpha', { truncated: true })
        : summary('beta', {
          calls: 9,
          ledgerFrom: 1000,
          attention: [{ kind: 'failed_calls', failureClass: 'dependency_unavailable', calls: 4 }],
        })))
    const onKeeper = vi.fn()
    const view = render(html`<${ActivitySummaryPanel} keepers=${['alpha', 'beta', 'gamma']} waiting=${0}
      onKeeper=${onKeeper} read=${read} now=${now} />`)
    await waitFor(() => expect(view.container.querySelector('.as-coverage [data-failed]')).not.toBeNull())
    expect(read).toHaveBeenCalledWith('alpha', 1000, 4600, expect.any(AbortSignal))
    const busy = Array.from(view.container.querySelectorAll('.as-keeper button'), node => node.textContent)
    expect(busy).toEqual(['beta', 'alpha'])
    const alpha = view.container.querySelectorAll('.as-keeper .as-counts')[1]?.textContent ?? ''
    expect(alpha).toMatch(/^호출 5건 · 턴 2개 · 마지막 /)
    expect(alpha).not.toContain('진행 중')
    const attention = Array.from(view.container.querySelectorAll('.as-attention'), node => node.textContent)
    expect(attention).toEqual([
      'beta실패한 호출 4건 · 외부 서비스 응답 없음',
      'alpha턴 7이 「오류」로 끝났습니다 · 호출 3건',
      'alpha앞 턴과 같은 호출 2건 · 턴 1개',
      'alpha실패한 호출 1건 · 분류 없음',
    ])
    expect(view.container.querySelector('.as-coverage')?.textContent).toContain('alpha: 가장 최근 호출만 셌습니다.')
    expect(view.container.querySelector('.as-coverage')?.textContent).toContain('gamma: 읽지 못했습니다. timeout')
    // beta's ledger starts at the window start: nothing is missing before it.
    expect(view.container.querySelector('.as-coverage')?.textContent).not.toContain('beta:')
    fireEvent.click(view.getByText('beta', { selector: '.as-attention button' }))
    expect(onKeeper).toHaveBeenCalledWith('beta')
  })

  it('reads again for a new period and hands waiting decisions to the timeline', async () => {
    const read = vi.fn(async (keeper: string) => ok(summary(keeper)))
    const onWaiting = vi.fn()
    const view = render(html`<${ActivitySummaryPanel} keepers=${['alpha']} waiting=${2}
      onWaiting=${onWaiting} onKeeper=${() => undefined} read=${read} now=${now} />`)
    await waitFor(() => expect(read).toHaveBeenCalledTimes(1))
    await act(async () => {
      fireEvent.change(view.getByLabelText('기간'), { target: { value: '24h' } })
    })
    const { from, until } = presetRange('24h', now())
    await waitFor(() => expect(read).toHaveBeenLastCalledWith('alpha', from, until, expect.any(AbortSignal)))
    fireEvent.click(view.getByText('응답을 기다리는 결정 2건 보기'))
    expect(onWaiting).toHaveBeenCalledTimes(1)
  })

  it('says so when no Keeper called in the period', async () => {
    const read = vi.fn(async (keeper: string) => ok(summary(keeper, { calls: 0, turns: [], attention: [] })))
    const view = render(html`<${ActivitySummaryPanel} keepers=${['alpha']} waiting=${0}
      onKeeper=${() => undefined} read=${read} now=${now} />`)
    await waitFor(() => expect(view.queryByText('이 기간에 호출한 Keeper가 없습니다.')).not.toBeNull())
    expect(view.getByText('호출 없는 Keeper 1명')).toBeTruthy()
    expect(view.getByText('눈여겨볼 것이 없습니다.')).toBeTruthy()
    expect(view.getByText('기다리는 응답이 없습니다.')).toBeTruthy()
  })
})

describe('the timeline summary button', () => {
  it('opens the summary only when a Keeper can be read', () => {
    const empty = render(html`<${ConnectorTimeline} sources=${[]} rows=${[]} renderResult=${() => null} />`)
    expect(empty.queryByText('요약')).toBeNull()
    cleanup()
    const view = render(html`<${ConnectorTimeline} sources=${[{ name: 'alpha', ownership: undefined, connections: [] }]}
      rows=${[]} renderResult=${() => null} />`)
    const button = view.getByText('요약').closest('button')
    expect(button?.getAttribute('aria-pressed')).toBe('false')
    expect(view.container.querySelector('.as-panel')).toBeNull()
    if (button) fireEvent.click(button)
    expect(button?.getAttribute('aria-pressed')).toBe('true')
    expect(view.container.querySelector('.as-panel')).not.toBeNull()
  })
})
