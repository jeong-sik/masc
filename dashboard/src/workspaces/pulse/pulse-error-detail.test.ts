import type { KeepersApiToolApprovalModesQuery$data } from '../../__generated__/KeepersApiToolApprovalModesQuery.graphql'
import { graphqlOperation } from '../../test-support/graphql-request'
import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import {
  isKeepersRosterGqlUrl,
  makeKeepersRosterGqlEnvelope,
} from '../../test-support/keepers-graphql'
import { html } from '../../lib/html'
import { render, cleanup, fireEvent, waitFor } from '@testing-library/react'
import { resourceCache } from '../../core/resource-cache'
import { resetAuthStateForTests, authSession } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { resetObserverStateForTests } from '../../core/observer'
import { resetTimeWindowForTests } from '../../core/time-window'
import { decodePulseKeepers } from './pulse-data'
import { buildAttentionQueue } from './pulse-model'
import { PulseWorkspace } from './index'
import { decodeKeeperRoster, needsRosterAttention } from '../keepers/keepers-api'
import { KeeperHeader } from '../keepers/keeper-header'
import type { PulseKeeperRow } from './types'

describe('Pulse keeper error detail — typed decode and surfaces', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetTimeWindowForTests('24h')
    resetObserverStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it('keeps a healthy Keeper with a recovered lane failure out of Attention Queue', () => {
    const gate = {
      keepers: [{
        name: 'recovered-keeper',
        status: 'running',
        phase: 'idle',
        health: 'healthy',
        attention: { state: 'clear' },
        paused: false,
        keepalive_running: true,
        runtime_id: 'working-provider',
        runtime_lane_observation: {
          evidence: {
            failures: [{
              runtime_id: 'prior-provider',
              attempt: 0,
              dispatch: 'dispatched',
              failure: { cause: { kind: 'provider_rate_limited' } },
              summary: 'The prior provider limited the request',
            }],
          },
        },
      }],
    }
    const keepers = decodePulseKeepers(gate)
    expect(keepers[0]?.runtime_lane_failures).toHaveLength(1)
    expect(buildAttentionQueue({ approvals: [], asks: [], keepers })).toEqual([])
    const roster = decodeKeeperRoster(gate)
    expect(roster[0]?.runtime_lane_failures).toHaveLength(1)
    expect(needsRosterAttention(roster[0]!)).toBe(false)
  })

  it('decodes runtime_blocker_class and lane attempt/dispatch/provider without prose matching', () => {
    const rows = decodePulseKeepers({
      keepers: [
        {
          name: 'e-masc-the-leader',
          status: 'running',
          phase: 'running',
          health: 'failing',
          paused: false,
          keepalive_running: true,
          runtime_id: 'vibe_acp',
          attention: { state: 'blocked', summary: 'Provider runtime error from vibe_acp (rate_limited): quota exhausted' },
          runtime_blocker_summary: 'Provider runtime error from vibe_acp (rate_limited): quota exhausted',
          runtime_blocker_signature: 'rate_limited: quota exhausted',
          runtime_blocker_class: 'provider_runtime_error',
          runtime_lane_observation: {
            state: 'observed',
            evidence: {
              failures: [
                {
                  runtime_id: 'vibe_acp',
                  attempt: 1,
                  dispatch: 'dispatched',
                  failure: { cause: { kind: 'provider_rate_limited', provider: 'vibe_acp', detail: 'quota exhausted' } },
                  api_candidate_fault: { kind: 'binding', fact: 'rate_limit' },
                  summary: 'Runtime provider vibe_acp rate-limited the request: quota exhausted',
                },
              ],
              terminal: { kind: 'not_observed' },
            },
            turn: { trace_id: 't-1', turn_count: 42, ended_at: '2026-11-25T00:00:00Z' },
            error: null,
          },
          last_failure: { cause: 'provider', at_unix: 1_700_000_050 },
        },
        {
          name: 'code-reviewer-father',
          status: 'running',
          phase: 'idle',
          health: 'healthy',
          paused: false,
          keepalive_running: true,
          runtime_id: 'claude-code',
          attention: { state: 'retrying' },
          runtime_blocker_summary: 'Current turn was cancelled by explicit operator request.',
          runtime_blocker_signature: null,
          runtime_blocker_class: 'operator_interrupt',
          runtime_lane_observation: {
            evidence: {
              failures: [
                {
                  runtime_id: 'claude-code',
                  attempt: 0,
                  dispatch: 'dispatched',
                  failure: { cause: { kind: 'operator_cancelled' } },
                  summary: 'operator interrupted the turn',
                },
              ],
              terminal: { kind: 'not_observed' },
            },
          },
          last_failure: { cause: 'turn', at_unix: 1_700_000_000 },
        },
      ],
    })

    expect(rows).toHaveLength(2)
    const failing = rows[0]!
    expect(failing.runtime_blocker_class).toBe('provider_runtime_error')
    expect(failing.runtime_blocker_summary).toBe('Provider runtime error from vibe_acp (rate_limited): quota exhausted')
    expect(failing.runtime_lane_failures).toHaveLength(1)
    const lane = failing.runtime_lane_failures![0]!
    expect(lane.runtime_id).toBe('vibe_acp')
    expect(lane.attempt).toBe(1)
    expect(lane.dispatch).toBe('dispatched')
    expect(lane.failure_kind).toBe('provider_rate_limited')
    expect(lane.provider).toBe('vibe_acp')
    expect(lane.fault_kind).toBe('rate_limit')

    const cancelled = rows[1]!
    expect(cancelled.runtime_blocker_class).toBe('operator_interrupt')
    expect(cancelled.runtime_blocker_summary).toBe('Current turn was cancelled by explicit operator request.')

    // buildAttentionQueue surfaces the blocked Keeper from the server's verdict (no prose heuristic)
    const queue = buildAttentionQueue({ approvals: [], asks: [], keepers: rows })
    const names = queue.map((q) => q.keeper)
    expect(names).toContain('e-masc-the-leader')
    const failingItem = queue.find((q) => q.keeper === 'e-masc-the-leader')!
    expect(failingItem.kind).toBe('keeper_failure')
    expect((failingItem.raw as PulseKeeperRow).runtime_blocker_summary).toBe('Provider runtime error from vibe_acp (rate_limited): quota exhausted')
    expect((failingItem.raw as PulseKeeperRow).runtime_blocker_class).toBe('provider_runtime_error')
  })

  it('decodes keeper roster lane typed fields and keepers header shows byte-verified detail', () => {
    const items = decodeKeeperRoster({
      keepers: [
        {
          name: 'roster-fixture-keeper',
          ownership: { kind: 'operator' },
          status: 'running',
          phase: 'running',
          health: 'failing',
          paused: false,
          keepalive_running: true,
          activation_mode: 'autonomous',
          runtime_id: 'gemini.gemini-api',
          attention: { state: 'blocked', summary: 'Provider runtime error from gemini.gemini-api (auth): invalid key' },
          runtime_blocker_summary: 'Provider runtime error from gemini.gemini-api (auth): invalid key',
          runtime_blocker_signature: null,
          runtime_blocker_class: 'provider_runtime_error',
          runtime_lane_observation: {
            evidence: {
              failures: [
                {
                  runtime_id: 'gemini.gemini-api',
                  attempt: 0,
                  dispatch: 'rejected_before_dispatch',
                  failure: { cause: { kind: 'provider_auth_required', provider: 'gemini.gemini-api', detail: 'invalid key' } },
                  summary: 'Runtime provider gemini.gemini-api authentication required: invalid key',
                },
              ],
              terminal: { kind: 'not_observed' },
            },
          },
          last_failure: { cause: 'provider', at_unix: 1_700_000_200 },
          next_action: 'inspect_provider_runtime_cause',
        },
      ],
    })
    expect(items[0]!.runtime_blocker_class).toBe('provider_runtime_error')
    expect(items[0]!.runtime_lane_failures![0]!.provider).toBe('gemini.gemini-api')
    expect(items[0]!.runtime_lane_failures![0]!.attempt).toBe(0)

    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) === 'KeepersApiToolApprovalModesQuery') {
        const data: KeepersApiToolApprovalModesQuery$data = {
          keeperToolApprovalModes: { defaultMode: 'AUTO', overrides: [], restoreError: null },
        }
        return Response.json({ data })
      }
      return new Response(null, { status: 404 })
    }))
    const hdr = render(
      html`<${KeeperHeader}
        keeper=${items[0]!}
        activeTab="chat"
        onSelectTab=${vi.fn()}
        onLifecycleMutated=${vi.fn()}
        onDeleted=${vi.fn()}
      />`,
    )
    // Header keeps the blocked pill visible while detailed typed diagnostics live in the Status popover
    expect(hdr.container.textContent).toContain('⚠ 막힘')
    fireEvent.click(hdr.getByRole('button', { name: 'Keeper 런타임 상태 세부정보' }))
    const region = hdr.getByRole('region', { name: 'Keeper 런타임 진단' })
    const diagnostics = region.textContent
    // Retain the driver's raw candidate ordinal alongside the one-based label.
    expect(diagnostics).toContain('Provider runtime error from gemini.gemini-api (auth): invalid key')
    expect(diagnostics).toContain('provider_runtime_error')
    expect(diagnostics).toContain('gemini.gemini-api')
    const first = region.querySelector('[data-candidate-index="0"]')
    expect(first?.textContent).toContain('후보 1')
    expect(first?.textContent).toContain('rejected_before_dispatch')
    hdr.unmount()
  })

  it.each(['provider', 'effect_review_required'])('shows %s evidence and the current action in the preview and keeps the canonical route', async (cause) => {
    const review = cause === 'effect_review_required'
    const summary = review
      ? 'Check the result before another attempt'
      : 'Provider runtime error from vibe_acp (rate_limited): quota exhausted'
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
        const url = String(input)
        const json = (data: unknown) =>
          new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } })
        if (url.includes('/api/v1/dashboard/shell')) {
          return json({ counts: { keepers: 1, configured_keepers: 1 }, groups: [] })
        }
        if (isKeepersRosterGqlUrl(url, init)) {
          return json(makeKeepersRosterGqlEnvelope({
            keepers: [
              {
                name: 'e-masc-the-leader',
                status: 'running',
                phase: 'running',
                health: 'failing',
                attention: { state: 'blocked', summary },
                paused: false,
                keepalive_running: true,
                runtime_id: 'vibe_acp',
                runtime_blocker_summary: summary,
                runtime_blocker_signature: review ? null : 'rate_limited: quota exhausted',
                runtime_blocker_class: review ? cause : 'provider_runtime_error',
                runtime_lane_observation: {
                  evidence: {
                    failures: [
                      {
                        runtime_id: 'vibe_acp',
                        attempt: 2,
                        dispatch: 'dispatched',
                        failure: { cause: { kind: 'provider_rate_limited', provider: 'vibe_acp', detail: 'quota exhausted' } },
                        summary: 'Runtime provider vibe_acp rate-limited the request: quota exhausted',
                      },
                    ],
                    terminal: { kind: 'not_observed' },
                  },
                },
                last_failure: { cause, at_unix: 1_700_000_050 },
                operator_disposition: review ? 'operator_action_required' : null,
                operator_disposition_reason: review ? 'config_invalid' : null,
              },
            ],
          }))
        }
        return json({ keepers: [], pending: [], asks: [], tree: [], posts: [], data: {}, points: [] })
      }),
    )

    const onNavigate = vi.fn()
    const onInspect = vi.fn()
    const { container, getAllByRole } = render(
      html`<${PulseWorkspace} subroute="" onNavigate=${onNavigate} onInspect=${onInspect} />`,
    )
    await waitFor(() => {
      expect(getAllByRole('button', { name: '미리보기' }).length).toBeGreaterThan(0)
      expect(container.textContent).toContain(summary)
    })

    // Click 미리보기 on keeper_failure — payload must carry structured render
    const previewBtns = getAllByRole('button', { name: '미리보기' })
    fireEvent.click(previewBtns[0]!)
    expect(onInspect).toHaveBeenCalled()
    const payload = onInspect.mock.calls[0]![0] as {
      kind: string
      title: string
      render?: () => unknown
      data: unknown
    }
    expect(payload.kind).toBe('keeper_failure')
    expect(typeof payload.render).toBe('function')
    // Rendered drawer content must contain byte-verified fields (summary, provider, attempt)
    const rendered = render(html`<div>${payload.render!()}</div>`)
    expect(rendered.container.textContent).toContain(summary)
    if (review) {
      const action = rendered.container.querySelector('.pulse-keeper-error-next')?.textContent
      expect(action).toContain('실행 결과 확인')
      expect(action).toContain('반영됐는지 확인')
      expect(action).not.toContain('config_invalid')
    } else {
      expect(rendered.container.textContent).toContain('rate_limited: quota exhausted')
    }
    expect(rendered.container.textContent).toContain('vibe_acp')
    expect(rendered.container.textContent).toContain('attempt 2')
    rendered.unmount()

    // 이동 routes to canonical keeper detail (chat tab) where header banner shows same typed detail
    const moveBtns = getAllByRole('button', { name: '이동' })
    fireEvent.click(moveBtns[0]!)
    expect(onNavigate).toHaveBeenCalledWith('/keepers/e-masc-the-leader/chat')
  })
})
