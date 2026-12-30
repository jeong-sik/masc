// @vitest-environment jsdom

// React's development build reports two children under one key on console.error.
import { html } from '../../lib/html'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { keeperBarSlot, screenShortSide, viewportHeight, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { KeeperHeader } from './keeper-header'
import { mapRelayKeeperRosterPage } from './keeper-roster-relay'
import rosterQuery, { type KeeperRosterRelayQuery } from '../../__generated__/KeeperRosterRelayQuery.graphql'
import { fetchRelayQuery, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { makeKeepersRosterGqlEnvelope } from '../../test-support/keepers-graphql'
import { keeperRosterRows } from '../../test-support/keeper-rows'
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

describe('the Keeper header on a phone on its side', () => {
  it('joins the bar after the name above a conversation, and opens its menu in the top layer', () => {
    const bar = document.createElement('div')
    document.body.append(bar)
    const size = { width: viewportWidth.value, height: viewportHeight.value, short: screenShortSide.value }
    const props = (compact: boolean) => html`<${KeeperHeader} keeper=${keeper([queued('이벤트 큐')])} activeTab="chat" compact=${compact}
      onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`
    try {
      act(() => { viewportWidth.value = 926; viewportHeight.value = 428; screenShortSide.value = 428; keeperBarSlot.value = bar })
      const view = render(props(true))
      const hero = bar.querySelector('header.kp-hero')
      expect(hero).not.toBeNull()
      expect(view.container.querySelector('header.kp-hero')).toBeNull()
      // The bar holds the tab picker already.
      expect(hero!.querySelector('.kp-detail-nav')).toBeNull()
      expect(hero!.querySelector('[data-testid="keeper-meta-popover"], .pm-popover')).toBeNull()
      fireEvent.click(view.getByTestId('keeper-meta-menu'))
      expect(bar.querySelector('[data-testid="keeper-meta-popover"]')?.getAttribute('data-viewport')).toBe('true')

      // Any other tab keeps its full header in place.
      view.rerender(props(false))
      expect(bar.querySelector('header.kp-hero')).toBeNull()
      expect(view.container.querySelector('header.kp-hero')).not.toBeNull()

      // Upright, the conversation's header stays in place too.
      view.rerender(props(true))
      act(() => { viewportWidth.value = 428; viewportHeight.value = 926 })
      expect(bar.querySelector('header.kp-hero')).toBeNull()
      expect(view.container.querySelector('header.kp-hero')).not.toBeNull()
    } finally {
      act(() => { viewportWidth.value = size.width; viewportHeight.value = size.height; screenShortSide.value = size.short; keeperBarSlot.value = null })
      bar.remove()
    }
  })

  it('says a failed request in place above the conversation, not in the one-row bar', async () => {
    const bar = document.createElement('div')
    document.body.append(bar)
    const size = { width: viewportWidth.value, height: viewportHeight.value, short: screenShortSide.value }
    vi.spyOn(globalThis, 'fetch').mockImplementation(async () => Response.json({ error: { message: '연결 끊김' } }, { status: 500 }))
    const active_turn = {
      lane: 'chat_operation', started_at_unix: 10, interrupt_token: 'cbd9ed04-5dfa-434c-8cfb-8d6a759034e2',
      preview: {
        status_text: '', activity: 'waiting', open_activities: null, preparation: null, work_context: null,
        text_tail: '', last_tool: null, last_failure: null, runtime_id: 'rt-1', updated_at_unix: 11, revision: null,
      },
    } satisfies KeeperRosterItem['active_turn']
    try {
      act(() => {
        authSession.value = makeSignedInSession({ role: 'admin' })
        viewportWidth.value = 926; viewportHeight.value = 428; screenShortSide.value = 428; keeperBarSlot.value = bar
      })
      const view = render(html`<${KeeperHeader} keeper=${{ ...keeper([]), active_turn }} activeTab="chat" compact=${true}
        onSelectTab=${vi.fn()} onLifecycleMutated=${vi.fn()} onDeleted=${vi.fn()} />`)
      fireEvent.click(bar.querySelector<HTMLButtonElement>('[data-interrupt="true"]')!)
      await waitFor(() => expect(view.container.querySelector('[role="alert"]')?.textContent).toContain('결과 미확인'))
      expect(bar.querySelector('[role="alert"]')).toBeNull()
    } finally {
      act(() => { viewportWidth.value = size.width; viewportHeight.value = size.height; screenShortSide.value = size.short; keeperBarSlot.value = null })
      act(() => { resetAuthStateForTests() })
      bar.remove()
    }
  })
})

describe('the waiting rows of the Keeper header', () => {
  it('reads the current action and the associated receipt separately through the compiled roster query', async () => {
    const observation = {
      ...keeper([]), operator_disposition: 'effect_review_required', operator_disposition_reason: 'terminal_effect_failed',
      receipt_disposition: { kind: 'retry_later', reason: 'provider_runtime_error' },
    }
    const body = makeKeepersRosterGqlEnvelope({ keepers: [observation] })
    try {
      const result = await fetchRelayQuery<KeeperRosterRelayQuery>(rosterQuery, {}, {
        fetchImpl: async () => new Response(JSON.stringify(body), {
          headers: { 'Content-Type': 'application/json' },
        }),
      })
      if (!result.ok) throw new Error(result.error.message)
      const mapped = mapRelayKeeperRosterPage(result.value.keepers, 1)
      if (!mapped.ok) throw new Error(mapped.error.message)
      const row = mapped.value.listing.rows[0]!
      expect(row.operator_disposition).toBe(observation.operator_disposition)
      expect(row.operator_disposition_reason).toBe(observation.operator_disposition_reason)
      expect(row.receipt_disposition).toEqual(observation.receipt_disposition)
    } finally {
      resetRelayEnvironmentForTest()
    }
  })

  it('separates the last failed request from the current runtime and never promotes a fallback attempt', () => {
    const endedAt = '2026-12-12T14:19:58Z'
    const terminal = {
      kind: 'candidate', runtime_id: 'earlier-path', attempt: 0, summary: 'attempt detail',
      failure: { cause: { kind: 'provider_quota_exhausted', detail: 'attempt detail' } },
    }
    const renderHeader = (state: string, disposition: string, final: unknown, recorded: unknown = {
      kind: disposition, reason: 'provider_runtime_error',
    }) => {
      const [entry] = keeperRosterRows([{
        ...keeper([]), operator_disposition: disposition, operator_disposition_reason: 'provider_runtime_error',
        receipt_disposition: recorded,
        runtime_lane_observation: {
          state, turn: { ended_at: endedAt }, evidence: { failures: [terminal], terminal: final },
        },
      }])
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
    expect(view.getByText('정상')).toBeTruthy()
    expect(view.queryByTestId('keeper-last-provider-request')).toBeNull()
    fireEvent.click(view.getByTestId('keeper-meta-menu'))
    const previous = view.getByTestId('keeper-last-provider-request')
    expect(previous.textContent).toContain('제공자 사용 한도 초과')
    expect(previous.textContent).toContain('earlier-path')
    expect(previous.querySelector('time')?.dateTime).toBe(endedAt)
    // Before the model settings are read, nothing tells whether that id is an order.
    expect(view.queryByTestId('keeper-goes-by')).toBeNull()
    expect(view.getByTestId('keeper-model-now').textContent).toBe('지금 부르는 모델current-candidate')
    expect(view.getByRole('region', { name: 'Keeper 런타임 진단', hidden: true }).textContent).toContain('1번째')
    expect(view.container.textContent?.split('attempt detail')).toHaveLength(2)
    view.rerender(renderHeader('observed', 'retry_later', { ...terminal, failure: { cause: { kind: 'provider_rate_limited' } } }))
    expect(view.getByTestId('keeper-last-provider-request').textContent).toContain('제공자 요청 빈도 제한')
    view.rerender(renderHeader('observed', 'effect_review_required', terminal, {
      kind: 'retry_later', reason: 'provider_runtime_error',
    }))
    expect(view.getByTestId('keeper-last-provider-request').textContent).toContain('earlier-path')
    view.rerender(renderHeader('observed', 'retry_later', terminal, null))
    expect(view.queryByTestId('keeper-last-provider-request')).toBeNull()
    view.rerender(renderHeader('observed', 'retry_later', terminal, { kind: 'pass_next_model', reason: 'runtime_fallback' }))
    expect(view.queryByTestId('keeper-last-provider-request')).toBeNull()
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
