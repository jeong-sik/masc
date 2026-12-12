// @vitest-environment jsdom

// React's development build reports two children under one key on console.error.
import { html } from '../../lib/html'
import { cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { KeeperHeader } from './keeper-header'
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
