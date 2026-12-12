// @vitest-environment jsdom

// React's development build reports two children under one key on console.error.
import { html } from '../../lib/html'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { KeeperHeader } from './keeper-header'
import { decodeKeeperRoster } from './keepers-api'
import type { KeeperRosterItem, KeeperWaitingHead } from './types'

const keeper = (heads: readonly KeeperWaitingHead[]): KeeperRosterItem => ({
  name: 'alpha', ownership: { kind: 'operator' }, status: 'running', phase: 'running', health: 'healthy', paused: false, keepalive_running: true,
  activation_mode: 'autonomous', runtime_id: 'rt-1', sandbox_profile: 'microvm', group: 'co',
  context_ratio: 0.4, context_tokens: 1, context_max: 2, context_unavailable_reason: null,
  attention: { state: 'clear' },
  runtime_blocker_summary: null, last_failure: null, directory_issue: null, turns_24h: 3,
  candle_balance_milli: '0', portrait_equipment: null, chat_control_token: null, active_turn: null,
  waiting_summary: { state: 'waiting', count: heads.length, primary_reason: heads[0]?.what ?? null, due_at: null, heads },
})
const queued = (what: string): KeeperWaitingHead => ({
  source: 'event_queue_pending', what, next_action: 'keeper_drain_event_queue', due_at: null,
})

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

describe('the waiting rows of the Keeper header', () => {
  it('separates the last failed request from the current runtime and never promotes a fallback attempt', () => {
    const endedAt = '2026-12-12T14:19:58Z'
    const terminal = {
      kind: 'candidate', runtime_id: 'earlier-path', attempt: 0, summary: 'attempt detail',
      failure: { cause: { kind: 'provider_quota_exhausted', detail: 'attempt detail' } },
    }
    const renderHeader = (state: string, disposition: string, final: unknown) => {
      const [entry] = decodeKeeperRoster({ keepers: [{
        ...keeper([]), operator_disposition: disposition, operator_disposition_reason: 'provider_runtime_error',
        runtime_lane_observation: {
          state, turn: { ended_at: endedAt }, evidence: { failures: [terminal], terminal: final },
        },
      }] })
      const active_turn = {
        lane: 'chat_operation', started_at_unix: 10,
        preview: {
          status_text: '', activity: 'waiting', open_activities: null, preparation: null, work_context: null,
          text_tail: '', last_tool: null, last_failure: null, runtime_id: 'current-candidate', updated_at_unix: 11, revision: null,
        },
      } satisfies KeeperRosterItem['active_turn']
      return html`<${KeeperHeader} keeper=${{ ...entry, active_turn }} activeTab="config"
        onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`
    }
    const view = render(renderHeader('observed', 'retry_later', terminal))
    expect(view.getByText('healthy')).toBeTruthy()
    expect(view.queryByTestId('keeper-last-provider-request')).toBeNull()
    fireEvent.click(view.getByTestId('keeper-meta-menu'))
    const previous = view.getByTestId('keeper-last-provider-request')
    expect(previous.textContent).toContain('제공자 사용 한도 초과')
    expect(previous.textContent).toContain('earlier-path')
    expect(previous.querySelector('time')?.dateTime).toBe(endedAt)
    expect(view.getByText('배정 경로').parentElement?.textContent).toContain('rt-1')
    expect(view.getByText('이번 턴 후보').parentElement?.textContent).toContain('current-candidate')
    expect(view.getByRole('region', { name: 'Keeper 런타임 진단', hidden: true }).textContent).toContain('후보 1')
    expect(view.container.textContent?.split('attempt detail')).toHaveLength(2)
    view.rerender(renderHeader('observed', 'retry_later', { ...terminal, failure: { cause: { kind: 'provider_rate_limited' } } }))
    expect(view.getByTestId('keeper-last-provider-request').textContent).toContain('제공자 요청 빈도 제한')
    for (const [state, disposition, final] of [
      ['observed', 'pass_next_model', terminal],
      ['observed', 'retry_later', { kind: 'not_observed' }],
      ['observed', 'retry_later', { ...terminal, failure: { cause: { kind: 'unknown_cause' } } }],
      ['unreadable', 'retry_later', terminal],
    ] as const) {
      view.rerender(renderHeader(state, disposition, final))
      expect(view.queryByTestId('keeper-last-provider-request')).toBeNull()
    }
  })

  it('keeps scheduled work out of the active backlog and exposes its full title on demand', () => {
    const title = '예약 실행 · 매일 아침 아홉 시 뉴스와 날씨 브리핑'
    const heads = [{ ...queued(title), source: 'schedule_waiting' }]
    const entry = {
      ...keeper(heads),
      waiting_summary: { state: 'idle', count: 4, state_holding_count: 0, heads, primary_reason: title, due_at: null },
    }
    const view = render(html`
      <${KeeperHeader} keeper=${entry} activeTab="config"
        onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />
    `)
    const status = view.getByRole('button', { name: /상태.*예약 4/ })
    expect(view.container.textContent).not.toContain(title)
    expect(status.textContent).not.toContain('대기 4')
    fireEvent.click(status)
    const scheduled = view.getByText(title)
    expect(scheduled.closest('[role=dialog]')).not.toBeNull()
    expect(scheduled.closest('details:not([open])')).toBeNull()
  })

  it('draws two rows of one source and one next action as two, each under its own key', () => {
    const complaints = vi.spyOn(console, 'error').mockImplementation(() => {})
    const view = render(html`
      <${KeeperHeader} keeper=${keeper([queued('보드 이벤트 3건'), queued('멘션 1건')])} activeTab="chat"
        onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />
    `)
    fireEvent.click(view.getByRole('button', { name: /Keeper 런타임 상태 세부정보/ }))
    const rows = [...view.container.querySelectorAll('.kp-diag-lane-meta')].map((row) => row.firstElementChild?.textContent)
    expect(rows).toEqual(['보드 이벤트 3건', '멘션 1건'])
    expect(complaints.mock.calls.map((call) => String(call[0])).filter((said) => said.includes('same key'))).toEqual([])
  })
})
